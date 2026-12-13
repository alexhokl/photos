package cmd

import (
	"context"
	"errors"
	"fmt"
	"net"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/alexhokl/photos/proto"
	"github.com/fsouza/fake-gcs-server/fakestorage"
	"github.com/spf13/cobra"
	"github.com/spf13/viper"
	"google.golang.org/grpc"
)

const testBucket = "test-bucket"

// startFakeGCS starts a fake GCS server holding testBucket and points the
// storage client library at it through STORAGE_EMULATOR_HOST.
func startFakeGCS(t *testing.T) *fakestorage.Server {
	t.Helper()
	server, err := fakestorage.NewServerWithOptions(fakestorage.Options{
		Scheme: "http",
		Host:   "127.0.0.1",
		Port:   0,
	})
	if err != nil {
		t.Fatalf("failed to start fake GCS server: %v", err)
	}
	t.Cleanup(server.Stop)
	server.CreateBucketWithOpts(fakestorage.CreateBucketOpts{Name: testBucket})
	t.Setenv("STORAGE_EMULATOR_HOST", strings.TrimPrefix(server.URL(), "http://"))
	return server
}

// freePort returns a loopback TCP port that was free a moment ago.
func freePort(t *testing.T) int {
	t.Helper()
	lis, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("failed to listen: %v", err)
	}
	port := lis.Addr().(*net.TCPAddr).Port
	_ = lis.Close()
	return port
}

// setViper sets viper overrides for the duration of the test. A nil
// override makes viper fall back to its other sources again.
func setViper(t *testing.T, values map[string]any) {
	t.Helper()
	for key, value := range values {
		viper.Set(key, value)
	}
	t.Cleanup(func() {
		for key := range values {
			viper.Set(key, nil)
		}
	})
}

func TestValidateFlags(t *testing.T) {
	valid := serveOptions{
		Port:             8080,
		ProxyPort:        8081,
		DatebaseFilePath: "photos.db",
		GCSBucket:        "bucket",
		WebPQuality:      80,
	}
	credentials := writeTempFile(t, "credentials.json", []byte("{}"))

	tests := []struct {
		name    string
		modify  func(o *serveOptions)
		wantErr string
	}{
		{"valid", func(o *serveOptions) {}, ""},
		{"zero port", func(o *serveOptions) { o.Port = 0 }, "invalid port number"},
		{"port too large", func(o *serveOptions) { o.Port = 65536 }, "invalid port number"},
		{"zero proxy port", func(o *serveOptions) { o.ProxyPort = 0 }, "invalid proxy port number"},
		{"proxy port too large", func(o *serveOptions) { o.ProxyPort = 70000 }, "invalid proxy port number"},
		{"empty database", func(o *serveOptions) { o.DatebaseFilePath = "" }, "database file path cannot be empty"},
		{"hostname without key", func(o *serveOptions) { o.Hostname = "photos" }, "both hostname and Tailscale auth key"},
		{"key without hostname", func(o *serveOptions) { o.TailscaleAuthKey = "key" }, "both hostname and Tailscale auth key"},
		{"hostname and key", func(o *serveOptions) { o.Hostname = "photos"; o.TailscaleAuthKey = "key" }, ""},
		{"empty bucket", func(o *serveOptions) { o.GCSBucket = "" }, "GCS bucket name cannot be empty"},
		{"missing credentials file", func(o *serveOptions) { o.GCSCredentials = "/nonexistent/creds.json" }, "GCS credentials file does not exist"},
		{"existing credentials file", func(o *serveOptions) { o.GCSCredentials = credentials }, ""},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			opts := valid
			test.modify(&opts)
			err := validateFlags(opts)
			if test.wantErr == "" {
				if err != nil {
					t.Errorf("unexpected error: %v", err)
				}
				return
			}
			if err == nil || !strings.Contains(err.Error(), test.wantErr) {
				t.Errorf("expected error containing %q but got: %v", test.wantErr, err)
			}
		})
	}
}

func TestBindEnvironmentVariablesToServeOptions(t *testing.T) {
	t.Run("viper values fill unset options", func(t *testing.T) {
		setViper(t, map[string]any{
			"ts_state_dir":    "/state",
			"ts_auth_key":     "key",
			"hostname":        "photos",
			"database":        "photos.db",
			"port":            9000,
			"proxy_port":      9001,
			"gcs_bucket":      "bucket",
			"gcs_project":     "project",
			"gcs_credentials": "creds.json",
			"gcs_prefix":      "prefix/",
			"webp_quality":    70,
		})
		cmd := &cobra.Command{}
		cmd.Flags().AddFlagSet(serveCmd.Flags())

		var opts serveOptions
		bindEnvironmentVariablesToServeOptions(cmd, &opts)

		expected := serveOptions{
			Port:                    9000,
			ProxyPort:               9001,
			DatebaseFilePath:        "photos.db",
			Hostname:                "photos",
			TailscaleAuthKey:        "key",
			TailscaleStateDirectory: "/state",
			GCSBucket:               "bucket",
			GCSProject:              "project",
			GCSCredentials:          "creds.json",
			GCSPrefix:               "prefix/",
			WebPQuality:             70,
		}
		if opts != expected {
			t.Errorf("expected %+v but got %+v", expected, opts)
		}
	})

	t.Run("set options and changed flags win", func(t *testing.T) {
		setViper(t, map[string]any{
			"ts_state_dir": "/state",
			"hostname":     "from-viper",
			"port":         9000,
			"proxy_port":   9001,
			"webp_quality": 70,
		})
		cmd := &cobra.Command{}
		flags := cmd.Flags()
		port := flags.Int("port", 0, "")
		proxyPort := flags.Int("proxy-port", 0, "")
		quality := flags.Int("webp-quality", 0, "")
		stateDir := flags.String("ts-state-dir", "", "")
		if err := flags.Parse([]string{"--port=1", "--proxy-port=2", "--webp-quality=3", "--ts-state-dir=/flag"}); err != nil {
			t.Fatalf("failed to parse flags: %v", err)
		}

		opts := serveOptions{
			Port:                    *port,
			ProxyPort:               *proxyPort,
			WebPQuality:             *quality,
			TailscaleStateDirectory: *stateDir,
			Hostname:                "from-flag",
		}
		bindEnvironmentVariablesToServeOptions(cmd, &opts)

		if opts.Port != 1 || opts.ProxyPort != 2 || opts.WebPQuality != 3 || opts.TailscaleStateDirectory != "/flag" || opts.Hostname != "from-flag" {
			t.Errorf("expected flag values to be kept but got %+v", opts)
		}
	})
}

func TestBindEnvironmentVariablesToRootOptions(t *testing.T) {
	setViper(t, map[string]any{"service": "photos.example.com:443", "insecure": true, "config": "/tmp/photos.yaml"})

	t.Run("viper values fill unset options", func(t *testing.T) {
		var opts rootOptions
		bindEnvironmentVariablesToRootOptions(&opts)
		expected := rootOptions{serviceURI: "photos.example.com:443", allowInsecureConnection: true, cfgFile: "/tmp/photos.yaml"}
		if opts != expected {
			t.Errorf("expected %+v but got %+v", expected, opts)
		}
	})

	t.Run("set options win", func(t *testing.T) {
		opts := rootOptions{serviceURI: "localhost:8080", allowInsecureConnection: true, cfgFile: "mine.yaml"}
		bindEnvironmentVariablesToRootOptions(&opts)
		expected := rootOptions{serviceURI: "localhost:8080", allowInsecureConnection: true, cfgFile: "mine.yaml"}
		if opts != expected {
			t.Errorf("expected %+v but got %+v", expected, opts)
		}
	})
}

func TestRootPersistentPreRunE(t *testing.T) {
	tests := []struct {
		name    string
		service any
		wantErr bool
	}{
		{"service missing", nil, true},
		{"service from viper", "localhost:8080", false},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			resetCommandOptions(t)
			setViper(t, map[string]any{"service": test.service})

			err := rootCmd.PersistentPreRunE(rootCmd, nil)
			if test.wantErr {
				if err == nil || !strings.Contains(err.Error(), `required flag "service" not set`) {
					t.Errorf("expected a missing service error but got: %v", err)
				}
				return
			}
			if err != nil {
				t.Errorf("unexpected error: %v", err)
			}
		})
	}
}

func TestExecute_Help(t *testing.T) {
	resetCommandOptions(t)
	rootOpts.cfgFile = filepath.Join(t.TempDir(), "photos.yaml")
	rootCmd.SetArgs([]string{"--help"})
	t.Cleanup(func() { rootCmd.SetArgs(nil) })

	stdout, _, err := captureOutput(t, func() error {
		// rootCmd binds its output streams lazily, so they follow os.Stdout.
		Execute()
		return nil
	})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	assertContainsAll(t, stdout, "A CLI application manages running server and client of photos", "serve")
}

func TestGetDatabaseConnection(t *testing.T) {
	path := filepath.Join(t.TempDir(), "photos.db")

	db, err := getDatabaseConnection(path)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if err := db.Exec("CREATE TABLE t (id INTEGER)").Error; err != nil {
		t.Errorf("expected a usable database but got: %v", err)
	}
	sqlDB, err := db.DB()
	if err != nil {
		t.Fatalf("failed to get sql.DB: %v", err)
	}
	_ = sqlDB.Close()
}

func TestGetGCSClientAndVerifyGCSBucket(t *testing.T) {
	startFakeGCS(t)
	ctx := context.Background()

	client, err := getGCSClient(ctx, serveOptions{})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	t.Cleanup(func() { _ = client.Close() })

	tests := []struct {
		bucket  string
		wantErr bool
	}{
		{testBucket, false},
		{"missing-bucket", true},
	}
	for _, test := range tests {
		t.Run(test.bucket, func(t *testing.T) {
			err := verifyGCSBucket(ctx, client, test.bucket)
			if test.wantErr && err == nil {
				t.Error("expected an error but got nil")
			}
			if !test.wantErr && err != nil {
				t.Errorf("unexpected error: %v", err)
			}
		})
	}
}

func TestGetGCSClient_InvalidCredentialsFile(t *testing.T) {
	t.Setenv("STORAGE_EMULATOR_HOST", "")
	credentials := writeTempFile(t, "credentials.json", []byte("not json"))

	_, err := getGCSClient(context.Background(), serveOptions{GCSCredentials: credentials})
	if err == nil {
		t.Error("expected an error for an invalid credentials file but got nil")
	}
}

// setServeOpts replaces serveOpts for the duration of the test.
func setServeOpts(t *testing.T, opts serveOptions) {
	t.Helper()
	saved := serveOpts
	serveOpts = opts
	t.Cleanup(func() { serveOpts = saved })
}

// validServeOptions returns options for runServe backed by a temporary
// database and the fake GCS bucket, listening on free loopback ports.
func validServeOptions(t *testing.T) serveOptions {
	t.Helper()
	return serveOptions{
		Port:             freePort(t),
		ProxyPort:        freePort(t),
		DatebaseFilePath: filepath.Join(t.TempDir(), "photos.db"),
		GCSBucket:        testBucket,
		WebPQuality:      80,
	}
}

func TestRunServe_Errors(t *testing.T) {
	t.Setenv("OTEL_SDK_DISABLED", "true")

	tests := []struct {
		name    string
		modify  func(t *testing.T, o *serveOptions)
		wantErr string
	}{
		{
			name:    "invalid flags",
			modify:  func(t *testing.T, o *serveOptions) { o.Port = 0 },
			wantErr: "invalid port number",
		},
		{
			name: "database directory missing",
			modify: func(t *testing.T, o *serveOptions) {
				o.DatebaseFilePath = filepath.Join(t.TempDir(), "missing", "photos.db")
			},
			wantErr: "failed to connect to database",
		},
		{
			name:    "missing bucket",
			modify:  func(t *testing.T, o *serveOptions) { o.GCSBucket = "missing-bucket" },
			wantErr: `failed to connect to GCS bucket "missing-bucket"`,
		},
		{
			name: "gRPC port in use",
			modify: func(t *testing.T, o *serveOptions) {
				o.Port = occupyPort(t)
			},
			wantErr: "address already in use",
		},
		{
			name: "proxy port in use",
			modify: func(t *testing.T, o *serveOptions) {
				o.ProxyPort = occupyPort(t)
			},
			wantErr: "address already in use",
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			startFakeGCS(t)
			opts := validServeOptions(t)
			test.modify(t, &opts)
			setServeOpts(t, opts)

			_, _, err := captureOutput(t, func() error { return runServe(newTestCommand(), nil) })
			if err == nil || !strings.Contains(err.Error(), test.wantErr) {
				t.Errorf("expected error containing %q but got: %v", test.wantErr, err)
			}
		})
	}
}

// occupyPort listens on a port on all interfaces until the test ends and
// returns it, so that runServe cannot bind it.
func occupyPort(t *testing.T) int {
	t.Helper()
	lis, err := net.Listen("tcp", ":0")
	if err != nil {
		t.Fatalf("failed to listen: %v", err)
	}
	t.Cleanup(func() { _ = lis.Close() })
	return lis.Addr().(*net.TCPAddr).Port
}

// TestRunServe_ServesAndShutsDownOnSignal starts the server, waits until it
// answers over gRPC and HTTP, then sends SIGINT to the test process, which
// runServe handles by shutting down gracefully.
func TestRunServe_ServesAndShutsDownOnSignal(t *testing.T) {
	t.Setenv("OTEL_SDK_DISABLED", "true")
	startFakeGCS(t)
	opts := validServeOptions(t)
	setServeOpts(t, opts)

	done := make(chan error, 1)
	go func() { done <- runServe(newTestCommand(), nil) }()

	// The gRPC server is served only after the signal handler is installed,
	// so a successful call means SIGINT will be caught by runServe.
	conn, err := grpc.NewClient(
		fmt.Sprintf("127.0.0.1:%d", opts.Port),
		grpc.WithTransportCredentials(getConnectionCredentials(false)),
	)
	if err != nil {
		t.Fatalf("failed to create client: %v", err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	client := proto.NewLibraryServiceClient(conn)

	deadline := time.Now().Add(10 * time.Second)
	for {
		select {
		case err := <-done:
			t.Fatalf("runServe returned early: %v", err)
		default:
		}
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		_, err := client.ListDirectories(ctx, &proto.ListDirectoriesRequest{})
		cancel()
		if err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("server did not become ready: %v", err)
		}
		time.Sleep(50 * time.Millisecond)
	}

	if err := syscall.Kill(syscall.Getpid(), syscall.SIGINT); err != nil {
		t.Fatalf("failed to send SIGINT: %v", err)
	}

	select {
	case err := <-done:
		if err != nil && !errors.Is(err, context.Canceled) {
			t.Errorf("unexpected error from runServe: %v", err)
		}
	case <-time.After(30 * time.Second):
		t.Fatal("runServe did not shut down after SIGINT")
	}
}

func TestInitConfig_ReadsConfigFile(t *testing.T) {
	resetCommandOptions(t)
	// An empty config file keeps viper's other sources unchanged for later tests.
	rootOpts.cfgFile = writeTempFile(t, "photos.yaml", []byte("{}\n"))

	initConfig()

	if got := viper.ConfigFileUsed(); got != rootOpts.cfgFile {
		t.Errorf("expected config file %q but got %q", rootOpts.cfgFile, got)
	}
}
