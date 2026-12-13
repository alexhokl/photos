package cmd

import (
	"bytes"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/alexhokl/photos/proto"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
)

// writeTempFile writes data to name in a new temporary directory and
// returns its path.
func writeTempFile(t *testing.T, name string, data []byte) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatalf("failed to write %s: %v", path, err)
	}
	return path
}

// TestRunCommands_ServerError checks that every client command reports an
// error returned by the server, wrapped with a message naming the operation.
func TestRunCommands_ServerError(t *testing.T) {
	serverErr := status.Error(codes.NotFound, "boom")

	tests := []struct {
		name string
		// setup sets the command's options; it runs after the options are reset.
		setup func(t *testing.T)
		run   func() error
		// wantAny lists acceptable error substrings (streaming uploads may
		// fail while sending or while receiving the response).
		wantAny []string
	}{
		{
			name: "copy photo",
			setup: func(t *testing.T) {
				copyPhotoOpts = copyPhotoOptions{sourceObjectID: "a.jpg", destinationObjectID: "b.jpg"}
			},
			run:     func() error { return runCopyPhoto(newTestCommand(), nil) },
			wantAny: []string{"failed to copy photo"},
		},
		{
			name: "move photo",
			setup: func(t *testing.T) {
				movePhotoOpts = movePhotoOptions{sourceObjectID: "a.jpg", destinationObjectID: "b.jpg"}
			},
			run:     func() error { return runMovePhoto(newTestCommand(), nil) },
			wantAny: []string{"failed to move photo"},
		},
		{
			name:    "delete photo",
			setup:   func(t *testing.T) { deleteOpts = deleteOptions{objectID: "a.jpg"} },
			run:     func() error { return runDelete(newTestCommand(), nil) },
			wantAny: []string{"failed to delete photo"},
		},
		{
			name:    "delete index",
			setup:   func(t *testing.T) { deleteIndexOpts = deleteIndexOptions{prefix: "album/"} },
			run:     func() error { return runDeleteIndex(newTestCommand(), nil) },
			wantAny: []string{"failed to delete index"},
		},
		{
			name:    "download",
			setup:   func(t *testing.T) { downloadOpts = downloadOptions{objectID: "a.jpg"} },
			run:     func() error { return runDownload(newTestCommand(), nil) },
			wantAny: []string{"failed to download"},
		},
		{
			name:    "download streaming",
			setup:   func(t *testing.T) { downloadStreamingOpts = downloadStreamingOptions{objectID: "a.jpg"} },
			run:     func() error { return runDownloadStreaming(newTestCommand(), nil) },
			wantAny: []string{"failed to receive metadata"},
		},
		{
			name:    "get index",
			setup:   func(t *testing.T) { getIndexOpts = getIndexOptions{prefix: "album/"} },
			run:     func() error { return runGetIndex(newTestCommand(), nil) },
			wantAny: []string{"failed to get index"},
		},
		{
			name:    "get photo",
			setup:   func(t *testing.T) { getPhotoOpts = getPhotoOptions{objectID: "a.jpg"} },
			run:     func() error { return runGetPhoto(newTestCommand(), nil) },
			wantAny: []string{"failed to get photo"},
		},
		{
			name:    "get signed url",
			setup:   func(t *testing.T) { getSignedUrlOpts = getSignedUrlOptions{objectID: "a.jpg"} },
			run:     func() error { return runGetSignedUrl(newTestCommand(), nil) },
			wantAny: []string{"failed to generate signed URL"},
		},
		{
			name:    "list directories",
			setup:   func(t *testing.T) {},
			run:     func() error { return runListDirectories(newTestCommand(), nil) },
			wantAny: []string{"failed to list directories"},
		},
		{
			name:    "list photos",
			setup:   func(t *testing.T) {},
			run:     func() error { return runListPhotos(newTestCommand(), nil) },
			wantAny: []string{"failed to list photos"},
		},
		{
			name:    "update database",
			setup:   func(t *testing.T) {},
			run:     func() error { return runUpdateDatabase(newTestCommand(), nil) },
			wantAny: []string{"failed to receive sync progress"},
		},
		{
			name:    "update index",
			setup:   func(t *testing.T) { updateIndexOpts = updateIndexOptions{prefix: "album/", markdown: "---\n---\n"} },
			run:     func() error { return runUpdateIndex(newTestCommand(), nil) },
			wantAny: []string{"failed to update index"},
		},
		{
			name: "update photo metadata",
			setup: func(t *testing.T) {
				updatePhotoMetadataOpts = updatePhotoMetadataOptions{objectID: "a.jpg", contentType: "image/png"}
			},
			run:     func() error { return runUpdatePhotoMetadata(newTestCommand(), nil) },
			wantAny: []string{"failed to update photo metadata"},
		},
		{
			name:    "update webp",
			setup:   func(t *testing.T) {},
			run:     func() error { return runUpdateWebp(newTestCommand(), nil) },
			wantAny: []string{"failed to receive webp update progress"},
		},
		{
			name:    "upload",
			setup:   func(t *testing.T) { uploadOpts = uploadOptions{filePath: writeTempFile(t, "a.jpg", []byte("data"))} },
			run:     func() error { return runUpload(newTestCommand(), nil) },
			wantAny: []string{"failed to upload"},
		},
		{
			name: "upload streaming",
			setup: func(t *testing.T) {
				uploadStreamingOpts = uploadStreamingOptions{filePath: writeTempFile(t, "a.jpg", []byte("data")), chunkSize: 2}
			},
			run:     func() error { return runUploadStreaming(newTestCommand(), nil) },
			wantAny: []string{"failed to complete upload", "failed to send"},
		},
		{
			name: "bulk upload streaming",
			setup: func(t *testing.T) {
				bulkUploadStreamingOpts = bulkUploadStreamingOptions{
					filePaths: []string{writeTempFile(t, "a.jpg", []byte("data"))},
					chunkSize: 2,
				}
			},
			run:     func() error { return runBulkUploadStreaming(newTestCommand(), nil) },
			wantAny: []string{"error receiving result from server", "failed to send"},
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			startTestServer(t, &fakeLibraryServer{err: serverErr}, &fakeByteServer{err: serverErr})
			test.setup(t)

			_, _, err := captureOutput(t, test.run)
			if err == nil {
				t.Fatal("expected an error but got nil")
			}
			matched := false
			for _, want := range test.wantAny {
				if strings.Contains(err.Error(), want) {
					matched = true
				}
			}
			if !matched {
				t.Errorf("expected error to contain one of %q, got: %v", test.wantAny, err)
			}
		})
	}
}

// TestRunCommands_InvalidServiceURI checks that every client command
// reports a service URI that cannot be parsed as a connection error.
func TestRunCommands_InvalidServiceURI(t *testing.T) {
	tests := []struct {
		name  string
		setup func(t *testing.T)
		run   func() error
	}{
		{"copy photo", func(t *testing.T) {}, func() error { return runCopyPhoto(newTestCommand(), nil) }},
		{"move photo", func(t *testing.T) {}, func() error { return runMovePhoto(newTestCommand(), nil) }},
		{"delete photo", func(t *testing.T) {}, func() error { return runDelete(newTestCommand(), nil) }},
		{"delete index", func(t *testing.T) {}, func() error { return runDeleteIndex(newTestCommand(), nil) }},
		{"download", func(t *testing.T) {}, func() error { return runDownload(newTestCommand(), nil) }},
		{"download streaming", func(t *testing.T) {}, func() error { return runDownloadStreaming(newTestCommand(), nil) }},
		{"get index", func(t *testing.T) {}, func() error { return runGetIndex(newTestCommand(), nil) }},
		{"get photo", func(t *testing.T) {}, func() error { return runGetPhoto(newTestCommand(), nil) }},
		{"get signed url", func(t *testing.T) {}, func() error { return runGetSignedUrl(newTestCommand(), nil) }},
		{"list directories", func(t *testing.T) {}, func() error { return runListDirectories(newTestCommand(), nil) }},
		{"list photos", func(t *testing.T) {}, func() error { return runListPhotos(newTestCommand(), nil) }},
		{"update database", func(t *testing.T) {}, func() error { return runUpdateDatabase(newTestCommand(), nil) }},
		{"update webp", func(t *testing.T) {}, func() error { return runUpdateWebp(newTestCommand(), nil) }},
		{
			"update index",
			func(t *testing.T) { updateIndexOpts = updateIndexOptions{markdown: "x"} },
			func() error { return runUpdateIndex(newTestCommand(), nil) },
		},
		{
			"update photo metadata",
			func(t *testing.T) { updatePhotoMetadataOpts = updatePhotoMetadataOptions{contentType: "image/png"} },
			func() error { return runUpdatePhotoMetadata(newTestCommand(), nil) },
		},
		{
			"upload",
			func(t *testing.T) { uploadOpts = uploadOptions{filePath: writeTempFile(t, "a.jpg", []byte("x"))} },
			func() error { return runUpload(newTestCommand(), nil) },
		},
		{
			"upload streaming",
			func(t *testing.T) {
				uploadStreamingOpts = uploadStreamingOptions{filePath: writeTempFile(t, "a.jpg", []byte("x")), chunkSize: 4}
			},
			func() error { return runUploadStreaming(newTestCommand(), nil) },
		},
		{
			"bulk upload streaming",
			func(t *testing.T) {
				bulkUploadStreamingOpts = bulkUploadStreamingOptions{
					filePaths: []string{writeTempFile(t, "a.jpg", []byte("x"))},
					chunkSize: 4,
				}
			},
			func() error { return runBulkUploadStreaming(newTestCommand(), nil) },
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			resetCommandOptions(t)
			// "%%" is not a valid URL escape, so grpc.NewClient rejects it.
			rootOpts.serviceURI = "%%"
			test.setup(t)

			_, _, err := captureOutput(t, test.run)
			if err == nil || !strings.Contains(err.Error(), "failed to connect to server") {
				t.Errorf("expected a connection error but got: %v", err)
			}
		})
	}
}

func TestRunCopyAndMovePhoto(t *testing.T) {
	tests := []struct {
		name        string
		setup       func()
		run         func() error
		wantHeading string
	}{
		{
			name: "copy",
			setup: func() {
				copyPhotoOpts = copyPhotoOptions{sourceObjectID: "src.jpg", destinationObjectID: "album/photo.jpg"}
			},
			run:         func() error { return runCopyPhoto(newTestCommand(), nil) },
			wantHeading: "Successfully copied photo",
		},
		{
			name: "move",
			setup: func() {
				movePhotoOpts = movePhotoOptions{sourceObjectID: "src.jpg", destinationObjectID: "album/photo.jpg"}
			},
			run:         func() error { return runMovePhoto(newTestCommand(), nil) },
			wantHeading: "Successfully moved photo",
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			library := &fakeLibraryServer{}
			startTestServer(t, library, nil)
			test.setup()

			stdout, _, err := captureOutput(t, test.run)
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			assertContainsAll(t, stdout,
				test.wantHeading,
				"Source:       src.jpg",
				"Destination:  album/photo.jpg",
				"Content Type: image/jpeg",
				"Size:         1234 bytes",
				"MD5 Hash:     abc123",
			)

			switch req := library.lastRequest().(type) {
			case *proto.CopyPhotoRequest:
				if req.GetSourceObjectId() != "src.jpg" || req.GetDestinationObjectId() != "album/photo.jpg" {
					t.Errorf("unexpected request: %v", req)
				}
			case *proto.RenamePhotoRequest:
				if req.GetSourceObjectId() != "src.jpg" || req.GetDestinationObjectId() != "album/photo.jpg" {
					t.Errorf("unexpected request: %v", req)
				}
			default:
				t.Errorf("unexpected request type %T", req)
			}
		})
	}
}

func TestRunDeleteAndDeleteIndex(t *testing.T) {
	tests := []struct {
		name     string
		failed   bool
		setup    func()
		run      func() error
		expected string
	}{
		{
			name:     "delete photo succeeds",
			setup:    func() { deleteOpts = deleteOptions{objectID: "a.jpg"} },
			run:      func() error { return runDelete(newTestCommand(), nil) },
			expected: "Successfully deleted photo: a.jpg\n",
		},
		{
			name:     "delete photo reports failure",
			failed:   true,
			setup:    func() { deleteOpts = deleteOptions{objectID: "a.jpg"} },
			run:      func() error { return runDelete(newTestCommand(), nil) },
			expected: "Failed to delete photo: a.jpg\n",
		},
		{
			name:     "delete index succeeds",
			setup:    func() { deleteIndexOpts = deleteIndexOptions{prefix: "album/"} },
			run:      func() error { return runDeleteIndex(newTestCommand(), nil) },
			expected: "Successfully deleted index file from: album/\n",
		},
		{
			name:     "delete index reports failure",
			failed:   true,
			setup:    func() { deleteIndexOpts = deleteIndexOptions{prefix: "album/"} },
			run:      func() error { return runDeleteIndex(newTestCommand(), nil) },
			expected: "Failed to delete index file from: album/\n",
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			startTestServer(t, &fakeLibraryServer{failed: test.failed}, nil)
			test.setup()

			stdout, _, err := captureOutput(t, test.run)
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if stdout != test.expected {
				t.Errorf("expected %q but got %q", test.expected, stdout)
			}
		})
	}
}

func TestRunDownload(t *testing.T) {
	data := []byte("raw photo bytes")

	t.Run("to stdout", func(t *testing.T) {
		startTestServer(t, nil, &fakeByteServer{data: data})
		downloadOpts = downloadOptions{objectID: "a.jpg"}

		stdout, stderr, err := captureOutput(t, func() error { return runDownload(newTestCommand(), nil) })
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if stdout != string(data) {
			t.Errorf("expected stdout %q but got %q", data, stdout)
		}
		if stderr != "" {
			t.Errorf("expected no stderr but got %q", stderr)
		}
	})

	t.Run("to file", func(t *testing.T) {
		startTestServer(t, nil, &fakeByteServer{data: data})
		path := filepath.Join(t.TempDir(), "out.jpg")
		downloadOpts = downloadOptions{objectID: "a.jpg", filePath: path}

		stdout, stderr, err := captureOutput(t, func() error { return runDownload(newTestCommand(), nil) })
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		got, readErr := os.ReadFile(path)
		if readErr != nil {
			t.Fatalf("failed to read output file: %v", readErr)
		}
		if !bytes.Equal(got, data) {
			t.Errorf("expected file content %q but got %q", data, got)
		}
		if stdout != "" {
			t.Errorf("expected no stdout but got %q", stdout)
		}
		assertContainsAll(t, stderr, "Successfully downloaded photo", "Object ID:    a.jpg", "Saved to:     "+path)
	})

	t.Run("unwritable file", func(t *testing.T) {
		startTestServer(t, nil, &fakeByteServer{data: data})
		downloadOpts = downloadOptions{objectID: "a.jpg", filePath: filepath.Join(t.TempDir(), "missing", "out.jpg")}

		_, _, err := captureOutput(t, func() error { return runDownload(newTestCommand(), nil) })
		if err == nil || !strings.Contains(err.Error(), "failed to write file") {
			t.Errorf("expected a write error but got: %v", err)
		}
	})
}

func TestRunDownloadStreaming(t *testing.T) {
	data := []byte("streamed photo bytes")

	tests := []struct {
		name       string
		server     *fakeByteServer
		toFile     bool
		badFile    bool
		wantErr    string
		wantStderr string
	}{
		{name: "to stdout in chunks", server: &fakeByteServer{data: data, chunkSize: 3}},
		{name: "skips message without chunk", server: &fakeByteServer{data: data, emptyMessage: true}},
		{name: "to file", server: &fakeByteServer{data: data, chunkSize: 4}, toFile: true, wantStderr: "Successfully downloaded photo (streaming)"},
		{name: "first message without metadata", server: &fakeByteServer{data: data, noMetadata: true}, wantErr: "first message did not contain metadata"},
		{name: "error after metadata", server: &fakeByteServer{data: data, streamErrAfterMetadata: status.Error(codes.Internal, "broken")}, wantErr: "failed to receive chunk"},
		{name: "cannot create file", server: &fakeByteServer{data: data}, badFile: true, wantErr: "failed to create output file"},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			startTestServer(t, nil, test.server)
			path := ""
			if test.toFile {
				path = filepath.Join(t.TempDir(), "out.jpg")
			}
			if test.badFile {
				path = filepath.Join(t.TempDir(), "missing", "out.jpg")
			}
			downloadStreamingOpts = downloadStreamingOptions{objectID: "a.jpg", filePath: path}

			stdout, stderr, err := captureOutput(t, func() error { return runDownloadStreaming(newTestCommand(), nil) })
			if test.wantErr != "" {
				if err == nil || !strings.Contains(err.Error(), test.wantErr) {
					t.Errorf("expected error containing %q but got: %v", test.wantErr, err)
				}
				return
			}
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}

			got := []byte(stdout)
			if test.toFile {
				var readErr error
				got, readErr = os.ReadFile(path)
				if readErr != nil {
					t.Fatalf("failed to read output file: %v", readErr)
				}
				assertContainsAll(t, stderr, test.wantStderr, "Object ID:    a.jpg", "Saved to:     "+path)
			}
			if !bytes.Equal(got, data) {
				t.Errorf("expected content %q but got %q", data, got)
			}
		})
	}
}

func TestRunGetIndex(t *testing.T) {
	markdown := "---\ntitle: Album\n---\nHello\n"

	t.Run("to stdout", func(t *testing.T) {
		library := &fakeLibraryServer{markdown: markdown}
		startTestServer(t, library, nil)
		getIndexOpts = getIndexOptions{prefix: "album/"}

		stdout, _, err := captureOutput(t, func() error { return runGetIndex(newTestCommand(), nil) })
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if stdout != markdown {
			t.Errorf("expected %q but got %q", markdown, stdout)
		}
		if req, ok := library.lastRequest().(*proto.GetMarkdownRequest); !ok || req.GetPrefix() != "album/" {
			t.Errorf("unexpected request: %v", library.lastRequest())
		}
	})

	t.Run("to file", func(t *testing.T) {
		startTestServer(t, &fakeLibraryServer{markdown: markdown}, nil)
		path := filepath.Join(t.TempDir(), "index.md")
		getIndexOpts = getIndexOptions{prefix: "album/", output: path}

		stdout, _, err := captureOutput(t, func() error { return runGetIndex(newTestCommand(), nil) })
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		got, readErr := os.ReadFile(path)
		if readErr != nil {
			t.Fatalf("failed to read output file: %v", readErr)
		}
		if string(got) != markdown {
			t.Errorf("expected file content %q but got %q", markdown, got)
		}
		assertContainsAll(t, stdout, "Successfully saved index file to: "+path)
	})

	t.Run("unwritable file", func(t *testing.T) {
		startTestServer(t, &fakeLibraryServer{markdown: markdown}, nil)
		getIndexOpts = getIndexOptions{prefix: "album/", output: filepath.Join(t.TempDir(), "missing", "index.md")}

		_, _, err := captureOutput(t, func() error { return runGetIndex(newTestCommand(), nil) })
		if err == nil || !strings.Contains(err.Error(), "failed to write file") {
			t.Errorf("expected a write error but got: %v", err)
		}
	})
}

func TestRunGetPhoto(t *testing.T) {
	t.Run("minimal photo", func(t *testing.T) {
		startTestServer(t, &fakeLibraryServer{}, nil)
		getPhotoOpts = getPhotoOptions{objectID: "album/photo.jpg"}

		stdout, _, err := captureOutput(t, func() error { return runGetPhoto(newTestCommand(), nil) })
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		assertContainsAll(t, stdout, "Photo Metadata", "Object ID:         album/photo.jpg", "System", "MD5 Hash:          abc123")
		for _, absent := range []string{"Camera", "Exposure Settings", "Location", "Video", "Original Filename"} {
			if strings.Contains(stdout, absent) {
				t.Errorf("expected output not to contain %q, got:\n%s", absent, stdout)
			}
		}
	})

	t.Run("all metadata", func(t *testing.T) {
		photo := &proto.Photo{
			ObjectId:          "album/clip.mov",
			Filename:          "clip.mov",
			OriginalFilename:  "IMG_0001.MOV",
			ThumbnailObjectId: "album/clip.thumb.jpg",
			WebpObjectId:      "album/clip.webp",
			ContentType:       "video/quicktime",
			SizeBytes:         42,
			HasDimensions:     true,
			Width:             1920,
			Height:            1080,
			HasDateTaken:      true,
			DateTaken:         "2026-05-01T10:00:00Z",
			CameraMake:        "Apple",
			CameraModel:       "iPhone",
			LensModel:         "Main",
			FocalLength:       6.9,
			Aperture:          1.8,
			ExposureTime:      0.004,
			Iso:               100,
			HasLocation:       true,
			Latitude:          22.3,
			Longitude:         114.2,
			IsVideo:           true,
			DurationSeconds:   95,
		}
		startTestServer(t, &fakeLibraryServer{photo: photo}, nil)
		getPhotoOpts = getPhotoOptions{objectID: "album/clip.mov"}

		stdout, _, err := captureOutput(t, func() error { return runGetPhoto(newTestCommand(), nil) })
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		assertContainsAll(t, stdout,
			"Original Filename: IMG_0001.MOV",
			"Thumbnail ID:      album/clip.thumb.jpg",
			"WebP ID:           album/clip.webp",
			"Dimensions:        1920 x 1080 pixels",
			"Date Taken:        2026-05-01T10:00:00Z",
			"Make:              Apple",
			"Model:             iPhone",
			"Lens:              Main",
			"Focal Length:      6.9mm",
			"Aperture:          f/1.8",
			"Shutter Speed:     1/250s",
			"ISO:               100",
			"Coordinates:       22.300000, 114.200000",
			"Duration:          1m 35s",
		)
	})

	t.Run("show photo", func(t *testing.T) {
		// 64x64 RGBA pixels encode to several 4096-byte Kitty chunks.
		img := image.NewNRGBA(image.Rect(0, 0, 64, 64))
		img.Set(1, 1, color.NRGBA{R: 255, A: 255})
		var buf bytes.Buffer
		if err := png.Encode(&buf, img); err != nil {
			t.Fatalf("failed to encode png: %v", err)
		}
		startTestServer(t, &fakeLibraryServer{}, &fakeByteServer{data: buf.Bytes(), chunkSize: 100})
		getPhotoOpts = getPhotoOptions{objectID: "album/photo.png", showPhoto: true}

		stdout, _, err := captureOutput(t, func() error { return runGetPhoto(newTestCommand(), nil) })
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		assertContainsAll(t, stdout, "\x1b_Ga=T,f=32,s=64,v=64,m=1;", "\x1b_Gm=1;", "\x1b_Gm=0;")
	})

	showPhotoErrors := []struct {
		name    string
		server  *fakeByteServer
		wantErr string
	}{
		{"download fails", &fakeByteServer{err: status.Error(codes.NotFound, "gone")}, "failed to receive metadata"},
		{"no metadata", &fakeByteServer{data: []byte("x"), noMetadata: true}, "first message did not contain metadata"},
		{"chunk fails", &fakeByteServer{data: []byte("x"), streamErrAfterMetadata: status.Error(codes.Internal, "broken")}, "failed to receive chunk"},
		{"not an image", &fakeByteServer{data: []byte("not an image")}, "failed to render photo"},
	}
	for _, test := range showPhotoErrors {
		t.Run("show photo "+test.name, func(t *testing.T) {
			startTestServer(t, &fakeLibraryServer{}, test.server)
			getPhotoOpts = getPhotoOptions{objectID: "album/photo.png", showPhoto: true}

			_, _, err := captureOutput(t, func() error { return runGetPhoto(newTestCommand(), nil) })
			if err == nil || !strings.Contains(err.Error(), test.wantErr) {
				t.Errorf("expected error containing %q but got: %v", test.wantErr, err)
			}
		})
	}
}

func TestRenderPhotoKitty_SingleChunk(t *testing.T) {
	img := image.NewNRGBA(image.Rect(0, 0, 2, 2))
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatalf("failed to encode png: %v", err)
	}

	stdout, _, err := captureOutput(t, func() error { return renderPhotoKitty(buf.Bytes()) })
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !strings.HasPrefix(stdout, "\x1b_Ga=T,f=32,s=2,v=2;") {
		t.Errorf("expected a single-chunk escape sequence but got %q", stdout)
	}
	if strings.Contains(stdout, "m=1") {
		t.Errorf("expected no continuation chunks but got %q", stdout)
	}
}

func TestFormatExposureTime(t *testing.T) {
	tests := []struct {
		input    float64
		expected string
	}{
		{2.5, "2.5s"},
		{1, "1.0s"},
		{0.5, "1/2s"},
		{0.004, "1/250s"},
		{0.001, "1/1000s"},
	}
	for _, test := range tests {
		t.Run(test.expected, func(t *testing.T) {
			if got := formatExposureTime(test.input); got != test.expected {
				t.Errorf("formatExposureTime(%v): expected %q but got %q", test.input, test.expected, got)
			}
		})
	}
}

func TestFormatDuration(t *testing.T) {
	tests := []struct {
		input    float64
		expected string
	}{
		{0, "0s"},
		{45.9, "45s"},
		{60, "1m 0s"},
		{90, "1m 30s"},
		{3725, "62m 5s"},
	}
	for _, test := range tests {
		t.Run(test.expected, func(t *testing.T) {
			if got := formatDuration(test.input); got != test.expected {
				t.Errorf("formatDuration(%v): expected %q but got %q", test.input, test.expected, got)
			}
		})
	}
}

func TestRunGetSignedUrl(t *testing.T) {
	library := &fakeLibraryServer{signedURL: "https://example.com/signed", expiresAt: "2026-12-31T00:00:00Z"}
	startTestServer(t, library, nil)
	getSignedUrlOpts = getSignedUrlOptions{objectID: "a.jpg", expirationSeconds: 60, method: "PUT"}

	stdout, _, err := captureOutput(t, func() error { return runGetSignedUrl(newTestCommand(), nil) })
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	expected := "Signed URL: https://example.com/signed\nExpires At: 2026-12-31T00:00:00Z\n"
	if stdout != expected {
		t.Errorf("expected %q but got %q", expected, stdout)
	}
	req, ok := library.lastRequest().(*proto.GenerateSignedUrlRequest)
	if !ok || req.GetObjectId() != "a.jpg" || req.GetExpirationSeconds() != 60 || req.GetMethod() != "PUT" {
		t.Errorf("unexpected request: %v", library.lastRequest())
	}
}

func TestRunListDirectories(t *testing.T) {
	tests := []struct {
		name     string
		prefixes []string
		expected string
	}{
		{"none", nil, "No directories found\n"},
		{"some", []string{"2025/", "2026/"}, "2025/\n2026/\n"},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			library := &fakeLibraryServer{prefixes: test.prefixes}
			startTestServer(t, library, nil)
			listDirectoriesOpts = listDirectoriesOptions{prefix: "20", recursive: true}

			stdout, _, err := captureOutput(t, func() error { return runListDirectories(newTestCommand(), nil) })
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if stdout != test.expected {
				t.Errorf("expected %q but got %q", test.expected, stdout)
			}
			req, ok := library.lastRequest().(*proto.ListDirectoriesRequest)
			if !ok || req.GetPrefix() != "20" || !req.GetRecursive() {
				t.Errorf("unexpected request: %v", library.lastRequest())
			}
		})
	}
}

func TestRunListPhotos(t *testing.T) {
	photos := []*proto.Photo{{ObjectId: "a.jpg"}, {ObjectId: "b.jpg"}}

	tests := []struct {
		name          string
		photos        []*proto.Photo
		nextPageToken string
		format        string
		check         func(t *testing.T, stdout string)
	}{
		{
			name:   "text with no photos",
			format: "text",
			check: func(t *testing.T, stdout string) {
				if stdout != "No photos found\n" {
					t.Errorf("unexpected output %q", stdout)
				}
			},
		},
		{
			name:   "json with no photos",
			format: "json",
			check: func(t *testing.T, stdout string) {
				if strings.TrimSpace(stdout) != "[]" {
					t.Errorf("unexpected output %q", stdout)
				}
			},
		},
		{
			name:   "text with photos",
			photos: photos,
			format: "text",
			check: func(t *testing.T, stdout string) {
				if stdout != "a.jpg\nb.jpg\n" {
					t.Errorf("unexpected output %q", stdout)
				}
			},
		},
		{
			name:          "json with photos and next page token",
			photos:        photos,
			nextPageToken: "next",
			format:        "json",
			check: func(t *testing.T, stdout string) {
				var result struct {
					Photos        []string `json:"photos"`
					NextPageToken string   `json:"next_page_token"`
				}
				if err := json.Unmarshal([]byte(stdout), &result); err != nil {
					t.Fatalf("invalid JSON %q: %v", stdout, err)
				}
				if strings.Join(result.Photos, ",") != "a.jpg,b.jpg" || result.NextPageToken != "next" {
					t.Errorf("unexpected result %+v", result)
				}
			},
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			library := &fakeLibraryServer{photos: test.photos, nextPageToken: test.nextPageToken}
			startTestServer(t, library, nil)
			listPhotosOpts = listPhotosOptions{prefix: "album/", pageSize: 10, pageToken: "tok", format: test.format}

			stdout, _, err := captureOutput(t, func() error { return runListPhotos(newTestCommand(), nil) })
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			test.check(t, stdout)
			req, ok := library.lastRequest().(*proto.ListPhotosRequest)
			if !ok || req.GetPrefix() != "album/" || req.GetPageSize() != 10 || req.GetPageToken() != "tok" {
				t.Errorf("unexpected request: %v", library.lastRequest())
			}
		})
	}
}

func TestRunUpdateDatabase(t *testing.T) {
	library := &fakeLibraryServer{syncProgress: []*proto.SyncDatabaseProgress{
		{Phase: proto.SyncDatabaseProgress_PHASE_ADD, Processed: 1, Total: 2},
		{Phase: proto.SyncDatabaseProgress_PHASE_REMOVE, Processed: 2, Total: 2},
		{Complete: true, Added: 3, Removed: 1, MetadataUpdated: 2},
		{Phase: proto.SyncDatabaseProgress_PHASE_METADATA, Processed: 9, Total: 9},
	}}
	startTestServer(t, library, nil)
	updateDatabaseOpts = updateDatabaseOptions{updateMetadata: true, pauseInSeconds: 2}

	stdout, _, err := captureOutput(t, func() error { return runUpdateDatabase(newTestCommand(), nil) })
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	expected := "phase=PHASE_ADD processed=1/2\n" +
		"phase=PHASE_REMOVE processed=2/2\n" +
		"Sync complete: added=3 removed=1 metadata_updated=2\n"
	if stdout != expected {
		t.Errorf("expected %q but got %q", expected, stdout)
	}
	req, ok := library.lastRequest().(*proto.SyncDatabaseRequest)
	if !ok || !req.GetUpdateMetadata() || req.GetPauseBetweenObjectsSeconds() != 2 {
		t.Errorf("unexpected request: %v", library.lastRequest())
	}
}

func TestRunUpdateDatabase_StreamEndsWithoutComplete(t *testing.T) {
	startTestServer(t, &fakeLibraryServer{}, nil)

	stdout, _, err := captureOutput(t, func() error { return runUpdateDatabase(newTestCommand(), nil) })
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if stdout != "" {
		t.Errorf("expected no output but got %q", stdout)
	}
}

func TestRunUpdateWebp(t *testing.T) {
	library := &fakeLibraryServer{webpProgress: []*proto.UpdateWebpProgress{
		{Processed: 1, Total: 3, Generated: 1},
		{Processed: 3, Total: 3, Generated: 1, Skipped: 1, Failed: 1},
		{Complete: true, Generated: 1, Skipped: 1, Failed: 1},
	}}
	startTestServer(t, library, nil)
	updateWebpOpts = updateWebpOptions{pauseInSeconds: 1}

	stdout, _, err := captureOutput(t, func() error { return runUpdateWebp(newTestCommand(), nil) })
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	expected := "processed=1/3 generated=1 skipped=0 failed=0\n" +
		"processed=3/3 generated=1 skipped=1 failed=1\n" +
		"WebP update complete: generated=1 skipped=1 failed=1\n"
	if stdout != expected {
		t.Errorf("expected %q but got %q", expected, stdout)
	}
	if req, ok := library.lastRequest().(*proto.UpdateWebpRequest); !ok || req.GetPauseBetweenObjectsSeconds() != 1 {
		t.Errorf("unexpected request: %v", library.lastRequest())
	}

	t.Run("stream ends without complete", func(t *testing.T) {
		startTestServer(t, &fakeLibraryServer{}, nil)
		stdout, _, err := captureOutput(t, func() error { return runUpdateWebp(newTestCommand(), nil) })
		if err != nil || stdout != "" {
			t.Errorf("expected no output and no error but got %q, %v", stdout, err)
		}
	})
}

func TestRunUpdateIndex(t *testing.T) {
	t.Run("validation", func(t *testing.T) {
		tests := []struct {
			name    string
			opts    updateIndexOptions
			wantErr string
		}{
			{"no mode", updateIndexOptions{prefix: "album/"}, "one of --markdown, --file, or --editor must be provided"},
			{"two modes", updateIndexOptions{prefix: "album/", markdown: "x", editor: true}, "only one of --markdown, --file, or --editor can be provided"},
			{"missing file", updateIndexOptions{prefix: "album/", file: "/nonexistent/index.md"}, "failed to read file"},
		}
		for _, test := range tests {
			t.Run(test.name, func(t *testing.T) {
				startTestServer(t, nil, nil)
				updateIndexOpts = test.opts
				_, _, err := captureOutput(t, func() error { return runUpdateIndex(newTestCommand(), nil) })
				if err == nil || !strings.Contains(err.Error(), test.wantErr) {
					t.Errorf("expected error containing %q but got: %v", test.wantErr, err)
				}
			})
		}
	})

	tests := []struct {
		name         string
		opts         func(t *testing.T) updateIndexOptions
		wantMarkdown string
	}{
		{
			name: "markdown flag",
			opts: func(t *testing.T) updateIndexOptions {
				return updateIndexOptions{prefix: "album/", markdown: "---\n---\nhi"}
			},
			wantMarkdown: "---\n---\nhi",
		},
		{
			name: "file flag",
			opts: func(t *testing.T) updateIndexOptions {
				return updateIndexOptions{prefix: "album/", file: writeTempFile(t, "index.md", []byte("---\n---\nfrom file"))}
			},
			wantMarkdown: "---\n---\nfrom file",
		},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			library := &fakeLibraryServer{}
			startTestServer(t, library, nil)
			updateIndexOpts = test.opts(t)

			stdout, _, err := captureOutput(t, func() error { return runUpdateIndex(newTestCommand(), nil) })
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if stdout != "Successfully updated index file: album/index.md\n" {
				t.Errorf("unexpected output %q", stdout)
			}
			req, ok := library.lastRequest().(*proto.UpdateMarkdownRequest)
			if !ok || req.GetPrefix() != "album/" || req.GetMarkdown() != test.wantMarkdown {
				t.Errorf("unexpected request: %v", library.lastRequest())
			}
		})
	}
}

// installFakeEditor puts an executable named "editor" (a supported $EDITOR
// name) first on PATH. It appends a line to the file it is given, or exits
// with status 1 when fail is true.
func installFakeEditor(t *testing.T, fail bool) {
	t.Helper()
	dir := t.TempDir()
	script := "#!/bin/sh\necho 'edited' >> \"$1\"\n"
	if fail {
		script = "#!/bin/sh\nexit 1\n"
	}
	// #nosec G306 -- the fake editor must be executable
	if err := os.WriteFile(filepath.Join(dir, "editor"), []byte(script), 0o700); err != nil {
		t.Fatalf("failed to write fake editor: %v", err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Setenv("EDITOR", "editor")
}

func TestRunUpdateIndex_Editor(t *testing.T) {
	tests := []struct {
		name           string
		library        *fakeLibraryServer
		editorFails    bool
		editorEnv      string
		wantErr        string
		wantMarkdown   string
		skipFakeEditor bool
	}{
		{
			name:         "existing index",
			library:      &fakeLibraryServer{markdown: "---\ntitle: A\n---\nbody\n"},
			wantMarkdown: "---\ntitle: A\n---\nbody\nedited\n",
		},
		{
			name:         "index not found starts empty",
			library:      &fakeLibraryServer{getMarkdownErr: status.Error(codes.NotFound, "no index")},
			wantMarkdown: "---\n---\nedited\n",
		},
		{
			name:    "get index fails",
			library: &fakeLibraryServer{getMarkdownErr: status.Error(codes.Internal, "broken")},
			wantErr: "failed to get existing index",
		},
		{
			name:        "editor fails",
			library:     &fakeLibraryServer{},
			editorFails: true,
			wantErr:     "exited with error",
		},
		{
			name:           "unsupported editor",
			library:        &fakeLibraryServer{},
			skipFakeEditor: true,
			editorEnv:      "notepad",
			wantErr:        "unsupported EDITOR",
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			if test.skipFakeEditor {
				t.Setenv("EDITOR", test.editorEnv)
			} else {
				installFakeEditor(t, test.editorFails)
			}
			startTestServer(t, test.library, nil)
			updateIndexOpts = updateIndexOptions{prefix: "album/", editor: true}

			_, _, err := captureOutput(t, func() error { return runUpdateIndex(newTestCommand(), nil) })
			if test.wantErr != "" {
				if err == nil || !strings.Contains(err.Error(), test.wantErr) {
					t.Errorf("expected error containing %q but got: %v", test.wantErr, err)
				}
				return
			}
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			req, ok := test.library.lastRequest().(*proto.UpdateMarkdownRequest)
			if !ok || req.GetMarkdown() != test.wantMarkdown {
				t.Errorf("expected markdown %q but got request %v", test.wantMarkdown, test.library.lastRequest())
			}
		})
	}
}

func TestRunUpdatePhotoMetadata(t *testing.T) {
	t.Run("validation", func(t *testing.T) {
		tests := []struct {
			name    string
			opts    updatePhotoMetadataOptions
			wantErr string
		}{
			{"invalid metadata", updatePhotoMetadataOptions{objectID: "a.jpg", customMetadata: []string{"novalue"}}, "invalid metadata format: novalue"},
			{"nothing to update", updatePhotoMetadataOptions{objectID: "a.jpg"}, "at least one of --content-type or --metadata must be provided"},
		}
		for _, test := range tests {
			t.Run(test.name, func(t *testing.T) {
				startTestServer(t, nil, nil)
				updatePhotoMetadataOpts = test.opts
				_, _, err := captureOutput(t, func() error { return runUpdatePhotoMetadata(newTestCommand(), nil) })
				if err == nil || !strings.Contains(err.Error(), test.wantErr) {
					t.Errorf("expected error containing %q but got: %v", test.wantErr, err)
				}
			})
		}
	})

	t.Run("success", func(t *testing.T) {
		library := &fakeLibraryServer{}
		startTestServer(t, library, nil)
		updatePhotoMetadataOpts = updatePhotoMetadataOptions{
			objectID:       "a.jpg",
			contentType:    "image/png",
			customMetadata: []string{"album=trip", "note=a=b"},
		}

		stdout, _, err := captureOutput(t, func() error { return runUpdatePhotoMetadata(newTestCommand(), nil) })
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		assertContainsAll(t, stdout, "Photo metadata updated successfully", "Object ID:    album/photo.jpg", "Updated At:   2026-01-03T03:04:05Z")
		req, ok := library.lastRequest().(*proto.UpdatePhotoMetadataRequest)
		if !ok {
			t.Fatalf("unexpected request: %v", library.lastRequest())
		}
		if req.GetObjectId() != "a.jpg" || req.GetContentType() != "image/png" {
			t.Errorf("unexpected request: %v", req)
		}
		if req.GetCustomMetadata()["album"] != "trip" || req.GetCustomMetadata()["note"] != "a=b" {
			t.Errorf("unexpected custom metadata: %v", req.GetCustomMetadata())
		}
	})
}

func TestRunUpload(t *testing.T) {
	data := []byte("jpeg bytes")

	t.Run("validation", func(t *testing.T) {
		tests := []struct {
			name    string
			path    func(t *testing.T) string
			wantErr string
		}{
			{"missing file", func(t *testing.T) string { return "/nonexistent/a.jpg" }, "file not found"},
			{"directory", func(t *testing.T) string { return t.TempDir() }, "path is a directory, not a file"},
		}
		for _, test := range tests {
			t.Run(test.name, func(t *testing.T) {
				startTestServer(t, nil, nil)
				uploadOpts = uploadOptions{filePath: test.path(t)}
				_, _, err := captureOutput(t, func() error { return runUpload(newTestCommand(), nil) })
				if err == nil || !strings.Contains(err.Error(), test.wantErr) {
					t.Errorf("expected error containing %q but got: %v", test.wantErr, err)
				}
			})
		}
	})

	tests := []struct {
		name            string
		fileName        string
		objectID        string
		wantObjectID    string
		wantContentType string
	}{
		{"defaults object id to file name", "photo.jpg", "", "photo.jpg", "image/jpeg"},
		{"explicit object id", "photo.jpg", "album/renamed.jpg", "album/renamed.jpg", "image/jpeg"},
		{"unknown extension", "photo.unknownext", "", "photo.unknownext", "application/octet-stream"},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			byteServer := &fakeByteServer{}
			startTestServer(t, nil, byteServer)
			uploadOpts = uploadOptions{filePath: writeTempFile(t, test.fileName, data), objectID: test.objectID}

			stdout, _, err := captureOutput(t, func() error { return runUpload(newTestCommand(), nil) })
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			assertContainsAll(t, stdout,
				"Successfully uploaded photo",
				"Object ID:    "+test.wantObjectID,
				"Content Type: "+test.wantContentType,
				"Size:         10 bytes",
			)
			if got, ok := byteServer.uploadedData(test.wantObjectID); !ok || !bytes.Equal(got, data) {
				t.Errorf("expected server to receive %q for %s but got %q", data, test.wantObjectID, got)
			}
		})
	}
}

func TestRunUploadStreaming(t *testing.T) {
	data := []byte("streamed jpeg bytes")

	t.Run("validation", func(t *testing.T) {
		tests := []struct {
			name    string
			opts    func(t *testing.T) uploadStreamingOptions
			wantErr string
		}{
			{
				name: "non-positive chunk size",
				opts: func(t *testing.T) uploadStreamingOptions {
					return uploadStreamingOptions{filePath: "a.jpg", chunkSize: 0}
				},
				wantErr: "chunk size must be positive",
			},
			{
				name: "missing file",
				opts: func(t *testing.T) uploadStreamingOptions {
					return uploadStreamingOptions{filePath: "/nonexistent/a.jpg", chunkSize: 4}
				},
				wantErr: "file not found",
			},
			{
				name: "directory",
				opts: func(t *testing.T) uploadStreamingOptions {
					return uploadStreamingOptions{filePath: t.TempDir(), chunkSize: 4}
				},
				wantErr: "path is a directory, not a file",
			},
		}
		for _, test := range tests {
			t.Run(test.name, func(t *testing.T) {
				startTestServer(t, nil, nil)
				uploadStreamingOpts = test.opts(t)
				_, _, err := captureOutput(t, func() error { return runUploadStreaming(newTestCommand(), nil) })
				if err == nil || !strings.Contains(err.Error(), test.wantErr) {
					t.Errorf("expected error containing %q but got: %v", test.wantErr, err)
				}
			})
		}
	})

	tests := []struct {
		name            string
		fileName        string
		objectID        string
		wantObjectID    string
		wantContentType string
	}{
		{"defaults object id to file name", "photo.png", "", "photo.png", "image/png"},
		{"explicit object id", "photo.png", "album/x.png", "album/x.png", "image/png"},
		{"unknown extension", "photo.unknownext", "", "photo.unknownext", "application/octet-stream"},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			byteServer := &fakeByteServer{}
			startTestServer(t, nil, byteServer)
			uploadStreamingOpts = uploadStreamingOptions{
				filePath:  writeTempFile(t, test.fileName, data),
				objectID:  test.objectID,
				chunkSize: 4,
			}

			stdout, _, err := captureOutput(t, func() error { return runUploadStreaming(newTestCommand(), nil) })
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			assertContainsAll(t, stdout,
				"Successfully uploaded photo (streaming)",
				"Object ID:    "+test.wantObjectID,
				"Content Type: "+test.wantContentType,
				"Size:         19 bytes",
			)
			if got, ok := byteServer.uploadedData(test.wantObjectID); !ok || !bytes.Equal(got, data) {
				t.Errorf("expected server to receive %q for %s but got %q", data, test.wantObjectID, got)
			}
		})
	}
}

func TestRunBulkUploadStreaming_Success(t *testing.T) {
	tests := []struct {
		name     string
		files    map[string]string
		expected []string
	}{
		{
			name:     "all succeed",
			files:    map[string]string{"a.jpg": "aaaa", "b.png": "bbbbbbbb"},
			expected: []string{"[ok] a.jpg (4 bytes)", "[ok] b.png (8 bytes)", "Bulk upload complete: 2/2 succeeded\n"},
		},
		{
			name:     "some fail",
			files:    map[string]string{"a.jpg": "aaaa", "fail.jpg": "ff"},
			expected: []string{"[ok] a.jpg (4 bytes)", "[fail] fail.jpg: upload rejected", "Bulk upload complete: 1/2 succeeded, 1 failed\n"},
		},
		{
			name:     "empty file",
			files:    map[string]string{"empty.jpg": ""},
			expected: []string{"[ok] empty.jpg (0 bytes)", "Bulk upload complete: 1/1 succeeded\n"},
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			byteServer := &fakeByteServer{}
			startTestServer(t, nil, byteServer)
			dir := t.TempDir()
			var paths []string
			for name, content := range test.files {
				path := filepath.Join(dir, name)
				if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
					t.Fatalf("failed to write %s: %v", path, err)
				}
				paths = append(paths, path)
			}
			bulkUploadStreamingOpts = bulkUploadStreamingOptions{filePaths: paths, chunkSize: 3}

			stdout, _, err := captureOutput(t, func() error { return runBulkUploadStreaming(newTestCommand(), nil) })
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			assertContainsAll(t, stdout, test.expected...)
			for name, content := range test.files {
				if got, ok := byteServer.uploadedData(name); !ok || string(got) != content {
					t.Errorf("expected server to receive %q for %s but got %q", content, name, got)
				}
			}
		})
	}
}
