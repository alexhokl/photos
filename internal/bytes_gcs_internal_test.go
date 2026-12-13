package internal

import (
	"bytes"
	"context"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"net"
	"testing"

	"github.com/alexhokl/photos/proto"
	"google.golang.org/grpc"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/credentials/insecure"
	"google.golang.org/grpc/test/bufconn"
)

// testJPEG returns a small solid-colour JPEG image.
func testJPEG(t *testing.T) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 16, 16))
	for y := range 16 {
		for x := range 16 {
			img.Set(x, y, color.RGBA{R: 200, G: 100, B: 50, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, nil); err != nil {
		t.Fatalf("failed to encode JPEG: %v", err)
	}
	return buf.Bytes()
}

// dialBytesServer serves the BytesServer of env over an in-memory gRPC
// connection, authenticating every call as user 1.
func dialBytesServer(t *testing.T, env *testEnv) proto.ByteServiceClient {
	t.Helper()
	listener := bufconn.Listen(1 << 20)
	server := grpc.NewServer(
		grpc.UnaryInterceptor(DummyAuthenticationInterceptor),
		grpc.StreamInterceptor(DummyStreamAuthenticationInterceptor),
	)
	proto.RegisterByteServiceServer(server, env.bytes())
	go func() { _ = server.Serve(listener) }()
	t.Cleanup(server.Stop)

	conn, err := grpc.NewClient(
		"passthrough:///bufnet",
		grpc.WithContextDialer(func(ctx context.Context, _ string) (net.Conn, error) { return listener.DialContext(ctx) }),
		grpc.WithTransportCredentials(insecure.NewCredentials()),
	)
	if err != nil {
		t.Fatalf("failed to dial: %v", err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	return proto.NewByteServiceClient(conn)
}

func TestUpload_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	server := env.bytes()
	ctx := contextWithUserID(1)
	data := testJPEG(t)

	resp, err := server.Upload(ctx, &proto.UploadRequest{ObjectId: "trip/a.jpg", ContentType: "image/jpeg", Data: data})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if resp.GetPhoto().GetSizeBytes() != int64(len(data)) {
		t.Errorf("expected size %d but got %d", len(data), resp.GetPhoto().GetSizeBytes())
	}
	if resp.GetPhoto().GetWebpObjectId() == "" {
		t.Errorf("expected a WebP rendition to be generated")
	} else if !env.objectExists(t, resp.GetPhoto().GetWebpObjectId()) {
		t.Errorf("expected WebP object %s in storage", resp.GetPhoto().GetWebpObjectId())
	}
	if !env.photoRecordExists(t, "trip/a.jpg") {
		t.Errorf("expected photo record to be created")
	}

	// Data that is not a valid DNG is stored without a preview.
	resp, err = server.Upload(ctx, &proto.UploadRequest{ObjectId: "raw.dng", ContentType: "image/x-adobe-dng", Data: []byte("not a dng")})
	if err != nil {
		t.Fatalf("unexpected error for DNG: %v", err)
	}
	if resp.GetPhoto().GetObjectId() != "raw.dng" {
		t.Errorf("expected object ID raw.dng but got %q", resp.GetPhoto().GetObjectId())
	}
}

func TestDownload_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	server := env.bytes()
	ctx := contextWithUserID(1)
	data := testJPEG(t)
	env.putObject(t, "a.jpg", "image/jpeg", data, map[string]string{"camera_make": "Canon"})
	env.putObject(t, "notes.txt", "text/plain", []byte("plain text"), nil)

	tests := []struct {
		name          string
		objectID      string
		stripLocation bool
		expectedSize  int
	}{
		{"jpeg", "a.jpg", false, len(data)},
		{"jpeg stripped", "a.jpg", true, -1},
		{"not an image stripped", "notes.txt", true, len("plain text")},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			resp, err := server.Download(ctx, &proto.DownloadRequest{ObjectId: test.objectID, StripLocation: test.stripLocation})
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if len(resp.GetData()) == 0 {
				t.Fatalf("expected data")
			}
			if test.expectedSize >= 0 && len(resp.GetData()) != test.expectedSize {
				t.Errorf("expected %d bytes but got %d", test.expectedSize, len(resp.GetData()))
			}
			if resp.GetPhoto().GetSizeBytes() != int64(len(resp.GetData())) {
				t.Errorf("expected size_bytes to match data length")
			}
			if test.stripLocation && resp.GetPhoto().GetHasLocation() {
				t.Errorf("expected location to be cleared")
			}
		})
	}

	_, err := server.Download(ctx, &proto.DownloadRequest{ObjectId: "missing.jpg"})
	assertGRPCError(t, err, codes.NotFound)
}

func TestStreamingUploadAndDownload_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	client := dialBytesServer(t, env)
	ctx := context.Background()
	data := testJPEG(t)

	upload, err := client.StreamingUpload(ctx)
	if err != nil {
		t.Fatalf("failed to start upload: %v", err)
	}
	msgs := []*proto.StreamingUploadRequest{
		{Data: &proto.StreamingUploadRequest_Metadata{Metadata: &proto.PhotoMetadata{Filename: "s/a.jpg", ContentType: "image/jpeg"}}},
		{Data: &proto.StreamingUploadRequest_Chunk{Chunk: data[:len(data)/2]}},
		{Data: &proto.StreamingUploadRequest_Chunk{Chunk: data[len(data)/2:]}},
	}
	for _, msg := range msgs {
		if err := upload.Send(msg); err != nil {
			t.Fatalf("failed to send: %v", err)
		}
	}
	uploaded, err := upload.CloseAndRecv()
	if err != nil {
		t.Fatalf("upload failed: %v", err)
	}
	if uploaded.GetPhoto().GetSizeBytes() != int64(len(data)) {
		t.Errorf("expected size %d but got %d", len(data), uploaded.GetPhoto().GetSizeBytes())
	}
	if !env.photoRecordExists(t, "s/a.jpg") {
		t.Errorf("expected photo record to be created")
	}

	for _, strip := range []bool{false, true} {
		stream, err := client.StreamingDownload(ctx, &proto.StreamingDownloadRequest{ObjectId: "s/a.jpg", StripLocation: strip})
		if err != nil {
			t.Fatalf("failed to start download: %v", err)
		}
		var got []byte
		var metadata *proto.Photo
		for {
			msg, err := stream.Recv()
			if errors.Is(err, io.EOF) {
				break
			}
			if err != nil {
				t.Fatalf("download failed (strip=%v): %v", strip, err)
			}
			if m := msg.GetMetadata(); m != nil {
				metadata = m
			}
			got = append(got, msg.GetChunk()...)
		}
		if metadata == nil || metadata.GetObjectId() != "s/a.jpg" {
			t.Errorf("expected metadata for s/a.jpg (strip=%v) but got %v", strip, metadata)
		}
		if !strip && !bytes.Equal(got, data) {
			t.Errorf("expected downloaded data to match uploaded data")
		}
		if strip && len(got) == 0 {
			t.Errorf("expected stripped data")
		}
	}

	stream, err := client.StreamingDownload(ctx, &proto.StreamingDownloadRequest{ObjectId: "missing.jpg"})
	if err != nil {
		t.Fatalf("failed to start download: %v", err)
	}
	_, err = stream.Recv()
	assertGRPCError(t, err, codes.NotFound)
}

func TestStreamingUpload_InvalidFirstMessage(t *testing.T) {
	env := newTestEnv(t)
	client := dialBytesServer(t, env)

	tests := []struct {
		name string
		msgs []*proto.StreamingUploadRequest
	}{
		{"no messages", nil},
		{"chunk first", []*proto.StreamingUploadRequest{{Data: &proto.StreamingUploadRequest_Chunk{Chunk: []byte("x")}}}},
		{"empty filename", []*proto.StreamingUploadRequest{{Data: &proto.StreamingUploadRequest_Metadata{Metadata: &proto.PhotoMetadata{}}}}},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			upload, err := client.StreamingUpload(context.Background())
			if err != nil {
				t.Fatalf("failed to start upload: %v", err)
			}
			for _, msg := range test.msgs {
				if err := upload.Send(msg); err != nil {
					t.Fatalf("failed to send: %v", err)
				}
			}
			_, err = upload.CloseAndRecv()
			assertGRPCError(t, err, codes.InvalidArgument)
		})
	}
}

func TestBulkStreamingUpload_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	client := dialBytesServer(t, env)
	data := testJPEG(t)

	stream, err := client.BulkStreamingUpload(context.Background())
	if err != nil {
		t.Fatalf("failed to start bulk upload: %v", err)
	}
	for _, name := range []string{"bulk/a.jpg", "bulk/b.jpg"} {
		msgs := []*proto.StreamingUploadRequest{
			bulkMetadataMsg(name, "image/jpeg"),
			bulkChunkMsg(data),
			bulkEofMsg(),
		}
		for _, msg := range msgs {
			if err := stream.Send(msg); err != nil {
				t.Fatalf("failed to send: %v", err)
			}
		}
	}
	if err := stream.CloseSend(); err != nil {
		t.Fatalf("failed to close send: %v", err)
	}

	var results []*proto.BulkUploadFileResult
	for {
		result, err := stream.Recv()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			t.Fatalf("bulk upload failed: %v", err)
		}
		results = append(results, result)
	}
	if len(results) != 2 {
		t.Fatalf("expected 2 results but got %d", len(results))
	}
	for _, result := range results {
		if !result.GetSuccess() {
			t.Errorf("expected %s to succeed but got %q", result.GetObjectId(), result.GetErrorMessage())
		}
		if !env.objectExists(t, result.GetObjectId()) || !env.photoRecordExists(t, result.GetObjectId()) {
			t.Errorf("expected %s in storage and database", result.GetObjectId())
		}
	}
}
