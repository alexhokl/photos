package cmd

import (
	"bytes"
	"context"
	"io"
	"net"
	"os"
	"strings"
	"sync"
	"testing"

	"github.com/alexhokl/photos/proto"
	"github.com/spf13/cobra"
	"google.golang.org/grpc"
)

// testPhoto is the photo returned by the fake servers unless a test sets
// another one.
var testPhoto = &proto.Photo{
	ObjectId:    "album/photo.jpg",
	Filename:    "photo.jpg",
	ContentType: "image/jpeg",
	SizeBytes:   1234,
	Md5Hash:     "abc123",
	CreatedAt:   "2026-01-02T03:04:05Z",
	UpdatedAt:   "2026-01-03T03:04:05Z",
}

// fakeLibraryServer is a proto.LibraryServiceServer test double. When err is
// set every method returns it; otherwise each method returns the configured
// response and records the request it received.
type fakeLibraryServer struct {
	proto.UnimplementedLibraryServiceServer

	err            error
	getMarkdownErr error

	photo         *proto.Photo
	photos        []*proto.Photo
	nextPageToken string
	prefixes      []string
	markdown      string
	signedURL     string
	expiresAt     string
	failed        bool
	syncProgress  []*proto.SyncDatabaseProgress
	webpProgress  []*proto.UpdateWebpProgress

	mu       sync.Mutex
	requests []any
}

func (s *fakeLibraryServer) record(req any) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.requests = append(s.requests, req)
}

// lastRequest returns the most recent request received by the server.
func (s *fakeLibraryServer) lastRequest() any {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.requests) == 0 {
		return nil
	}
	return s.requests[len(s.requests)-1]
}

func (s *fakeLibraryServer) photoOrDefault() *proto.Photo {
	if s.photo != nil {
		return s.photo
	}
	return testPhoto
}

func (s *fakeLibraryServer) GetPhoto(_ context.Context, req *proto.GetPhotoRequest) (*proto.GetPhotoResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	return &proto.GetPhotoResponse{Photo: s.photoOrDefault()}, nil
}

func (s *fakeLibraryServer) ListPhotos(_ context.Context, req *proto.ListPhotosRequest) (*proto.ListPhotosResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	return &proto.ListPhotosResponse{Photos: s.photos, NextPageToken: s.nextPageToken}, nil
}

func (s *fakeLibraryServer) CopyPhoto(_ context.Context, req *proto.CopyPhotoRequest) (*proto.CopyPhotoResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	return &proto.CopyPhotoResponse{Photo: s.photoOrDefault()}, nil
}

func (s *fakeLibraryServer) RenamePhoto(_ context.Context, req *proto.RenamePhotoRequest) (*proto.RenamePhotoResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	return &proto.RenamePhotoResponse{Photo: s.photoOrDefault()}, nil
}

func (s *fakeLibraryServer) UpdatePhotoMetadata(_ context.Context, req *proto.UpdatePhotoMetadataRequest) (*proto.UpdatePhotoMetadataResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	return &proto.UpdatePhotoMetadataResponse{Photo: s.photoOrDefault()}, nil
}

func (s *fakeLibraryServer) GenerateSignedUrl(_ context.Context, req *proto.GenerateSignedUrlRequest) (*proto.GenerateSignedUrlResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	return &proto.GenerateSignedUrlResponse{SignedUrl: s.signedURL, ExpiresAt: s.expiresAt}, nil
}

func (s *fakeLibraryServer) DeletePhoto(_ context.Context, req *proto.DeletePhotoRequest) (*proto.DeletePhotoResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	return &proto.DeletePhotoResponse{Success: !s.failed}, nil
}

func (s *fakeLibraryServer) ListDirectories(_ context.Context, req *proto.ListDirectoriesRequest) (*proto.ListDirectoriesResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	return &proto.ListDirectoriesResponse{Prefixes: s.prefixes}, nil
}

func (s *fakeLibraryServer) SyncDatabase(req *proto.SyncDatabaseRequest, stream grpc.ServerStreamingServer[proto.SyncDatabaseProgress]) error {
	s.record(req)
	if s.err != nil {
		return s.err
	}
	for _, p := range s.syncProgress {
		if err := stream.Send(p); err != nil {
			return err
		}
	}
	return nil
}

func (s *fakeLibraryServer) UpdateWebp(req *proto.UpdateWebpRequest, stream grpc.ServerStreamingServer[proto.UpdateWebpProgress]) error {
	s.record(req)
	if s.err != nil {
		return s.err
	}
	for _, p := range s.webpProgress {
		if err := stream.Send(p); err != nil {
			return err
		}
	}
	return nil
}

func (s *fakeLibraryServer) GetMarkdown(_ context.Context, req *proto.GetMarkdownRequest) (*proto.GetMarkdownResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	if s.getMarkdownErr != nil {
		return nil, s.getMarkdownErr
	}
	return &proto.GetMarkdownResponse{Markdown: s.markdown, ObjectId: req.GetPrefix() + "index.md"}, nil
}

func (s *fakeLibraryServer) UpdateMarkdown(_ context.Context, req *proto.UpdateMarkdownRequest) (*proto.UpdateMarkdownResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	return &proto.UpdateMarkdownResponse{ObjectId: req.GetPrefix() + "index.md"}, nil
}

func (s *fakeLibraryServer) DeleteMarkdown(_ context.Context, req *proto.DeleteMarkdownRequest) (*proto.DeleteMarkdownResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	return &proto.DeleteMarkdownResponse{Success: !s.failed}, nil
}

// fakeByteServer is a proto.ByteServiceServer test double. When err is set
// every method returns it. Uploaded bytes are kept in uploaded, keyed by
// object ID (or filename for streaming uploads).
type fakeByteServer struct {
	proto.UnimplementedByteServiceServer

	err error
	// data is the content served by Download and StreamingDownload.
	data []byte
	// chunkSize splits data into chunks for StreamingDownload (default: one chunk).
	chunkSize int
	// noMetadata makes StreamingDownload send a chunk as its first message.
	noMetadata bool
	// emptyMessage makes StreamingDownload send a message with no chunk after metadata.
	emptyMessage bool
	// streamErrAfterMetadata makes StreamingDownload fail after sending metadata.
	streamErrAfterMetadata error

	mu       sync.Mutex
	uploaded map[string][]byte
	requests []any
}

func (s *fakeByteServer) record(req any) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.requests = append(s.requests, req)
}

func (s *fakeByteServer) store(objectID string, data []byte) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.uploaded == nil {
		s.uploaded = make(map[string][]byte)
	}
	s.uploaded[objectID] = data
}

func (s *fakeByteServer) uploadedData(objectID string) ([]byte, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	data, ok := s.uploaded[objectID]
	return data, ok
}

func (s *fakeByteServer) Upload(_ context.Context, req *proto.UploadRequest) (*proto.UploadResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	s.store(req.GetObjectId(), req.GetData())
	return &proto.UploadResponse{Photo: &proto.Photo{
		ObjectId:    req.GetObjectId(),
		Filename:    req.GetObjectId(),
		ContentType: req.GetContentType(),
		SizeBytes:   int64(len(req.GetData())),
	}}, nil
}

func (s *fakeByteServer) Download(_ context.Context, req *proto.DownloadRequest) (*proto.DownloadResponse, error) {
	s.record(req)
	if s.err != nil {
		return nil, s.err
	}
	return &proto.DownloadResponse{
		Data: s.data,
		Photo: &proto.Photo{
			ObjectId:    req.GetObjectId(),
			ContentType: "image/jpeg",
			SizeBytes:   int64(len(s.data)),
			Md5Hash:     "abc123",
		},
	}, nil
}

func (s *fakeByteServer) StreamingUpload(stream grpc.ClientStreamingServer[proto.StreamingUploadRequest, proto.UploadResponse]) error {
	if s.err != nil {
		return s.err
	}
	var metadata *proto.PhotoMetadata
	var buf bytes.Buffer
	for {
		req, err := stream.Recv()
		if err == io.EOF {
			break
		}
		if err != nil {
			return err
		}
		if m := req.GetMetadata(); m != nil {
			metadata = m
		}
		buf.Write(req.GetChunk())
	}
	s.record(metadata)
	s.store(metadata.GetFilename(), buf.Bytes())
	return stream.SendAndClose(&proto.UploadResponse{Photo: &proto.Photo{
		ObjectId:    metadata.GetFilename(),
		Filename:    metadata.GetFilename(),
		ContentType: metadata.GetContentType(),
		SizeBytes:   int64(buf.Len()),
	}})
}

// BulkStreamingUpload reports a failure for every file whose name contains
// "fail" and success for the rest.
func (s *fakeByteServer) BulkStreamingUpload(stream grpc.BidiStreamingServer[proto.StreamingUploadRequest, proto.BulkUploadFileResult]) error {
	if s.err != nil {
		return s.err
	}
	var metadata *proto.PhotoMetadata
	var buf bytes.Buffer
	for {
		req, err := stream.Recv()
		if err == io.EOF {
			return nil
		}
		if err != nil {
			return err
		}
		switch {
		case req.GetMetadata() != nil:
			metadata = req.GetMetadata()
			buf.Reset()
		case req.GetEndOfFile():
			name := metadata.GetFilename()
			s.store(name, bytes.Clone(buf.Bytes()))
			result := &proto.BulkUploadFileResult{ObjectId: name, Success: true, Photo: &proto.Photo{
				ObjectId:  name,
				SizeBytes: int64(buf.Len()),
			}}
			if strings.Contains(name, "fail") {
				result = &proto.BulkUploadFileResult{ObjectId: name, ErrorMessage: "upload rejected"}
			}
			if err := stream.Send(result); err != nil {
				return err
			}
		default:
			buf.Write(req.GetChunk())
		}
	}
}

func (s *fakeByteServer) StreamingDownload(req *proto.StreamingDownloadRequest, stream grpc.ServerStreamingServer[proto.StreamingDownloadResponse]) error {
	s.record(req)
	if s.err != nil {
		return s.err
	}
	if s.noMetadata {
		return stream.Send(&proto.StreamingDownloadResponse{Data: &proto.StreamingDownloadResponse_Chunk{Chunk: s.data}})
	}
	metadata := &proto.Photo{
		ObjectId:    req.GetObjectId(),
		ContentType: "image/jpeg",
		SizeBytes:   int64(len(s.data)),
		Md5Hash:     "abc123",
	}
	if err := stream.Send(&proto.StreamingDownloadResponse{Data: &proto.StreamingDownloadResponse_Metadata{Metadata: metadata}}); err != nil {
		return err
	}
	if s.streamErrAfterMetadata != nil {
		return s.streamErrAfterMetadata
	}
	if s.emptyMessage {
		if err := stream.Send(&proto.StreamingDownloadResponse{}); err != nil {
			return err
		}
	}
	chunkSize := s.chunkSize
	if chunkSize <= 0 {
		chunkSize = len(s.data)
	}
	for i := 0; i < len(s.data); i += chunkSize {
		end := min(i+chunkSize, len(s.data))
		if err := stream.Send(&proto.StreamingDownloadResponse{Data: &proto.StreamingDownloadResponse_Chunk{Chunk: s.data[i:end]}}); err != nil {
			return err
		}
	}
	return nil
}

func passthroughUnaryInterceptor(ctx context.Context, req any, _ *grpc.UnaryServerInfo, handler grpc.UnaryHandler) (any, error) {
	return handler(ctx, req)
}

func passthroughStreamInterceptor(srv any, ss grpc.ServerStream, _ *grpc.StreamServerInfo, handler grpc.StreamHandler) error {
	return handler(srv, ss)
}

// startTestServer starts an in-process gRPC server on a loopback port with
// the given fakes (nil means a zero-value fake), points rootOpts.serviceURI
// at it and resets every command's options. Everything is restored when the
// test ends.
func startTestServer(t *testing.T, library *fakeLibraryServer, byteServer *fakeByteServer) {
	t.Helper()
	if library == nil {
		library = &fakeLibraryServer{}
	}
	if byteServer == nil {
		byteServer = &fakeByteServer{}
	}

	lis, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("failed to listen: %v", err)
	}
	server := getGrpcServer(library, byteServer, passthroughUnaryInterceptor, passthroughStreamInterceptor)
	go func() { _ = server.Serve(lis) }()

	resetCommandOptions(t)
	rootOpts.serviceURI = lis.Addr().String()

	t.Cleanup(server.Stop)
}

// resetCommandOptions zeroes the package-level options of the client
// commands and restores their previous values when the test ends.
func resetCommandOptions(t *testing.T) {
	t.Helper()
	savedRoot := rootOpts
	savedCopy := copyPhotoOpts
	savedMove := movePhotoOpts
	savedDelete := deleteOpts
	savedDeleteIndex := deleteIndexOpts
	savedDownload := downloadOpts
	savedDownloadStreaming := downloadStreamingOpts
	savedGetIndex := getIndexOpts
	savedGetPhoto := getPhotoOpts
	savedGetSignedURL := getSignedUrlOpts
	savedListDirectories := listDirectoriesOpts
	savedListPhotos := listPhotosOpts
	savedUpdateDatabase := updateDatabaseOpts
	savedUpdateIndex := updateIndexOpts
	savedUpdatePhotoMetadata := updatePhotoMetadataOpts
	savedUpdateWebp := updateWebpOpts
	savedUpload := uploadOpts
	savedUploadStreaming := uploadStreamingOpts
	savedBulk := bulkUploadStreamingOpts

	rootOpts = rootOptions{}
	copyPhotoOpts = copyPhotoOptions{}
	movePhotoOpts = movePhotoOptions{}
	deleteOpts = deleteOptions{}
	deleteIndexOpts = deleteIndexOptions{}
	downloadOpts = downloadOptions{}
	downloadStreamingOpts = downloadStreamingOptions{}
	getIndexOpts = getIndexOptions{}
	getPhotoOpts = getPhotoOptions{}
	getSignedUrlOpts = getSignedUrlOptions{}
	listDirectoriesOpts = listDirectoriesOptions{}
	listPhotosOpts = listPhotosOptions{}
	updateDatabaseOpts = updateDatabaseOptions{}
	updateIndexOpts = updateIndexOptions{}
	updatePhotoMetadataOpts = updatePhotoMetadataOptions{}
	updateWebpOpts = updateWebpOptions{}
	uploadOpts = uploadOptions{}
	uploadStreamingOpts = uploadStreamingOptions{}
	bulkUploadStreamingOpts = bulkUploadStreamingOptions{}

	t.Cleanup(func() {
		rootOpts = savedRoot
		copyPhotoOpts = savedCopy
		movePhotoOpts = savedMove
		deleteOpts = savedDelete
		deleteIndexOpts = savedDeleteIndex
		downloadOpts = savedDownload
		downloadStreamingOpts = savedDownloadStreaming
		getIndexOpts = savedGetIndex
		getPhotoOpts = savedGetPhoto
		getSignedUrlOpts = savedGetSignedURL
		listDirectoriesOpts = savedListDirectories
		listPhotosOpts = savedListPhotos
		updateDatabaseOpts = savedUpdateDatabase
		updateIndexOpts = savedUpdateIndex
		updatePhotoMetadataOpts = savedUpdatePhotoMetadata
		updateWebpOpts = savedUpdateWebp
		uploadOpts = savedUpload
		uploadStreamingOpts = savedUploadStreaming
		bulkUploadStreamingOpts = savedBulk
	})
}

// newTestCommand returns a command whose context is set, as cobra does
// before calling RunE.
func newTestCommand() *cobra.Command {
	cmd := &cobra.Command{}
	cmd.SetContext(context.Background())
	return cmd
}

// captureOutput runs fn with os.Stdout and os.Stderr redirected to pipes and
// returns what was written to each, along with the error fn returned.
func captureOutput(t *testing.T, fn func() error) (stdout string, stderr string, err error) {
	t.Helper()
	savedStdout, savedStderr := os.Stdout, os.Stderr
	outR, outW, pipeErr := os.Pipe()
	if pipeErr != nil {
		t.Fatalf("failed to create pipe: %v", pipeErr)
	}
	errR, errW, pipeErr := os.Pipe()
	if pipeErr != nil {
		t.Fatalf("failed to create pipe: %v", pipeErr)
	}

	var outBuf, errBuf bytes.Buffer
	var wg sync.WaitGroup
	wg.Add(2)
	go func() { defer wg.Done(); _, _ = io.Copy(&outBuf, outR) }()
	go func() { defer wg.Done(); _, _ = io.Copy(&errBuf, errR) }()

	os.Stdout, os.Stderr = outW, errW
	defer func() { os.Stdout, os.Stderr = savedStdout, savedStderr }()

	err = fn()

	_ = outW.Close()
	_ = errW.Close()
	wg.Wait()
	_ = outR.Close()
	_ = errR.Close()
	return outBuf.String(), errBuf.String(), err
}

// assertContainsAll reports each substring of want that is missing from got.
func assertContainsAll(t *testing.T, got string, want ...string) {
	t.Helper()
	for _, w := range want {
		if !strings.Contains(got, w) {
			t.Errorf("expected output to contain %q, got:\n%s", w, got)
		}
	}
}
