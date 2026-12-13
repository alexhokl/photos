package internal

import (
	"bytes"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/alexhokl/photos/database"
	"github.com/alexhokl/photos/proto"
	"google.golang.org/grpc/codes"
)

// testVideo generates a one-second 32x32 MP4 with ffmpeg, skipping the test
// when ffmpeg or ffprobe is not installed.
func testVideo(t *testing.T) []byte {
	t.Helper()
	for _, tool := range []string{"ffmpeg", "ffprobe"} {
		if _, err := exec.LookPath(tool); err != nil {
			t.Skipf("%s not installed", tool)
		}
	}
	out := filepath.Join(t.TempDir(), "test.mp4")
	cmd := exec.Command("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "color=c=red:s=32x32:d=1", "-pix_fmt", "yuv420p", out) // #nosec G204 -- fixed arguments
	if output, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("failed to generate test video: %v: %s", err, output)
	}
	data, err := os.ReadFile(out) // #nosec G304 -- path in the test's temp dir
	if err != nil {
		t.Fatalf("failed to read test video: %v", err)
	}
	return data
}

func TestExtractVideoMetadata(t *testing.T) {
	data := testVideo(t)

	info, err := ExtractVideoMetadata(data, "clip.mp4")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if info.Width != 32 || info.Height != 32 {
		t.Errorf("expected 32x32 but got %dx%d", info.Width, info.Height)
	}
	if info.DurationSeconds < 0.9 || info.DurationSeconds > 1.1 {
		t.Errorf("expected a duration of about 1s but got %v", info.DurationSeconds)
	}
	if info.OriginalFilename != "clip.mp4" {
		t.Errorf("expected original filename clip.mp4 but got %q", info.OriginalFilename)
	}

	if _, err := ExtractVideoMetadata([]byte("not a video"), "bad.mp4"); err == nil {
		t.Errorf("expected an error for invalid video data")
	}
}

func TestGenerateVideoThumbnailFromData(t *testing.T) {
	data := testVideo(t)

	thumb, err := GenerateVideoThumbnail(data, 0)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if _, err := jpeg.Decode(bytes.NewReader(thumb)); err != nil {
		t.Errorf("expected a JPEG thumbnail but decoding failed: %v", err)
	}

	if _, err := GenerateVideoThumbnail([]byte("not a video"), 0); err == nil {
		t.Errorf("expected an error for invalid video data")
	}
}

func TestGenerateVideoThumbnailAndDNGPreview_Validation(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	ctx := contextWithUserID(1)
	env.putPhoto(t, 1, "a.jpg", "image/jpeg", []byte("x"), nil)

	tests := []struct {
		name string
		call func(objectID string) error
	}{
		{"video thumbnail", func(objectID string) error {
			_, err := server.GenerateVideoThumbnail(ctx, &proto.GenerateVideoThumbnailRequest{ObjectId: objectID})
			return err
		}},
		{"DNG preview", func(objectID string) error {
			_, err := server.GenerateDNGPreview(ctx, &proto.GenerateDNGPreviewRequest{ObjectId: objectID})
			return err
		}},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			assertGRPCError(t, test.call(""), codes.InvalidArgument)
			assertGRPCError(t, test.call("missing.mp4"), codes.NotFound)
			// a.jpg is neither a video nor a DNG file.
			assertGRPCError(t, test.call("a.jpg"), codes.InvalidArgument)
		})
	}
}

func TestRawBytesHandler_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	env.putObject(t, "dir/a.jpg", "image/jpeg", []byte("jpeg"), nil)
	env.putObject(t, "blob", "", []byte("raw"), nil)

	mux := http.NewServeMux()
	mux.Handle("GET /v1/photos/bytes/{object_id...}", DummyHTTPMiddleware(NewRawBytesHandler(&ByteServerDownloader{Server: env.bytes()})))

	tests := []struct {
		path        string
		status      int
		contentType string
		body        string
	}{
		{"/v1/photos/bytes/dir/a.jpg", http.StatusOK, "image/jpeg", "jpeg"},
		{"/v1/photos/bytes/missing.jpg", http.StatusNotFound, "", ""},
	}
	for _, test := range tests {
		t.Run(test.path, func(t *testing.T) {
			rec := httptest.NewRecorder()
			mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, test.path, nil))
			if rec.Code != test.status {
				t.Fatalf("expected status %d but got %d: %s", test.status, rec.Code, rec.Body.String())
			}
			if test.contentType != "" && rec.Header().Get("Content-Type") != test.contentType {
				t.Errorf("expected content type %q but got %q", test.contentType, rec.Header().Get("Content-Type"))
			}
			if test.body != "" && rec.Body.String() != test.body {
				t.Errorf("expected body %q but got %q", test.body, rec.Body.String())
			}
		})
	}
}

func TestGetFileExtension(t *testing.T) {
	tests := []struct {
		input    string
		expected string
	}{
		{"a.jpg", "jpg"},
		{"dir/a.b.png", "png"},
		{"noext", ""},
	}
	for _, test := range tests {
		t.Run(test.input, func(t *testing.T) {
			if result := getFileExtension(test.input); result != test.expected {
				t.Errorf("expected %q but got %q", test.expected, result)
			}
		})
	}
}

func TestCountMissingWebP(t *testing.T) {
	webp := "a.webp"
	empty := ""
	objects := []database.PhotoObject{
		{ObjectID: "a.jpg", WebpObjectID: &webp},
		{ObjectID: "b.jpg", WebpObjectID: &empty},
		{ObjectID: "c.jpg"},
	}
	if result := countMissingWebP(objects); result != 2 {
		t.Errorf("expected 2 but got %d", result)
	}
}
