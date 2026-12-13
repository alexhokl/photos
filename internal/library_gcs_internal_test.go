package internal

import (
	"testing"

	"github.com/alexhokl/photos/database"
	"github.com/alexhokl/photos/proto"
	"google.golang.org/grpc/codes"
)

func TestGetPhoto_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	ctx := contextWithUserID(1)

	thumb := "2024/clip_thumb.jpg"
	webp := "2024/photo.webp"
	photo := env.putPhoto(t, 1, "2024/photo.jpg", "image/jpeg", []byte("jpeg-bytes"), map[string]string{
		"camera_make":  "Canon",
		"camera_model": "R5",
	})
	photo.WebpObjectID = &webp
	if err := env.db.Save(photo).Error; err != nil {
		t.Fatalf("failed to update photo: %v", err)
	}
	video := env.putPhoto(t, 1, "2024/clip.mp4", "video/mp4", []byte("mp4-bytes"), nil)
	video.ThumbnailObjectID = &thumb
	if err := env.db.Save(video).Error; err != nil {
		t.Fatalf("failed to update video: %v", err)
	}
	// A record whose object is missing in GCS.
	if err := env.db.Create(&database.PhotoObject{ObjectID: "2024/gone.jpg", ContentType: "image/jpeg", MD5Hash: "x", UserID: 1}).Error; err != nil {
		t.Fatalf("failed to create record: %v", err)
	}
	// A photo of another user.
	env.putPhoto(t, 2, "2024/other.jpg", "image/jpeg", []byte("x"), nil)

	t.Run("photo", func(t *testing.T) {
		resp, err := server.GetPhoto(ctx, &proto.GetPhotoRequest{ObjectId: "2024/photo.jpg"})
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		p := resp.GetPhoto()
		if p.GetObjectId() != "2024/photo.jpg" {
			t.Errorf("expected object ID %q but got %q", "2024/photo.jpg", p.GetObjectId())
		}
		if p.GetSizeBytes() != int64(len("jpeg-bytes")) {
			t.Errorf("expected size %d but got %d", len("jpeg-bytes"), p.GetSizeBytes())
		}
		if p.GetIsVideo() {
			t.Errorf("expected a photo, not a video")
		}
		if p.GetWebpObjectId() != webp {
			t.Errorf("expected webp object ID %q but got %q", webp, p.GetWebpObjectId())
		}
	})

	t.Run("video", func(t *testing.T) {
		resp, err := server.GetPhoto(ctx, &proto.GetPhotoRequest{ObjectId: "2024/clip.mp4"})
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if !resp.GetPhoto().GetIsVideo() {
			t.Errorf("expected a video")
		}
		if resp.GetPhoto().GetThumbnailObjectId() != thumb {
			t.Errorf("expected thumbnail %q but got %q", thumb, resp.GetPhoto().GetThumbnailObjectId())
		}
	})

	errorTests := []struct {
		name     string
		objectID string
		code     codes.Code
	}{
		{"not in database", "2024/missing.jpg", codes.NotFound},
		{"not in storage", "2024/gone.jpg", codes.NotFound},
		{"other user", "2024/other.jpg", codes.NotFound},
	}
	for _, test := range errorTests {
		t.Run(test.name, func(t *testing.T) {
			_, err := server.GetPhoto(ctx, &proto.GetPhotoRequest{ObjectId: test.objectID})
			assertGRPCError(t, err, test.code)
		})
	}
}

func TestPhotoExists_WithDatabase(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	env.putPhoto(t, 1, "a/b.jpg", "image/jpeg", []byte("x"), nil)

	tests := []struct {
		objectID string
		userID   uint
		expected bool
	}{
		{"a/b.jpg", 1, true},
		{"a/b.jpg", 2, false},
		{"a/c.jpg", 1, false},
	}
	for _, test := range tests {
		t.Run(test.objectID, func(t *testing.T) {
			resp, err := server.PhotoExists(contextWithUserID(test.userID), &proto.PhotoExistsRequest{ObjectId: test.objectID})
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if resp.GetExists() != test.expected {
				t.Errorf("expected %v but got %v", test.expected, resp.GetExists())
			}
		})
	}
}

func TestCopyPhoto_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	ctx := contextWithUserID(1)
	env.putPhoto(t, 1, "src/a.jpg", "image/jpeg", []byte("content"), nil)
	env.putPhoto(t, 1, "src/existing.jpg", "image/jpeg", []byte("content"), nil)
	if err := env.db.Create(&database.PhotoObject{ObjectID: "src/gone.jpg", ContentType: "image/jpeg", MD5Hash: "x", UserID: 1}).Error; err != nil {
		t.Fatalf("failed to create record: %v", err)
	}

	t.Run("success", func(t *testing.T) {
		resp, err := server.CopyPhoto(ctx, &proto.CopyPhotoRequest{SourceObjectId: "src/a.jpg", DestinationObjectId: "dst/a.jpg"})
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if resp.GetPhoto().GetObjectId() != "dst/a.jpg" {
			t.Errorf("expected %q but got %q", "dst/a.jpg", resp.GetPhoto().GetObjectId())
		}
		if resp.GetPhoto().GetSizeBytes() != int64(len("content")) {
			t.Errorf("expected size %d but got %d", len("content"), resp.GetPhoto().GetSizeBytes())
		}
		for _, id := range []string{"src/a.jpg", "dst/a.jpg"} {
			if !env.objectExists(t, id) {
				t.Errorf("expected object %s in storage", id)
			}
			if !env.photoRecordExists(t, id) {
				t.Errorf("expected record %s in database", id)
			}
		}
		var dirCount int64
		env.db.Model(&database.PhotoDirectory{}).Where("path = ?", "dst").Count(&dirCount)
		if dirCount != 1 {
			t.Errorf("expected directory dst to be created")
		}
	})

	errorTests := []struct {
		name string
		src  string
		dst  string
		code codes.Code
	}{
		{"source not found", "src/none.jpg", "dst/none.jpg", codes.NotFound},
		{"destination exists", "src/a.jpg", "src/existing.jpg", codes.AlreadyExists},
		{"source missing in storage", "src/gone.jpg", "dst/gone.jpg", codes.NotFound},
	}
	for _, test := range errorTests {
		t.Run(test.name, func(t *testing.T) {
			_, err := server.CopyPhoto(ctx, &proto.CopyPhotoRequest{SourceObjectId: test.src, DestinationObjectId: test.dst})
			assertGRPCError(t, err, test.code)
		})
	}
}

func TestRenamePhoto_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	ctx := contextWithUserID(1)
	env.putPhoto(t, 1, "old/a.jpg", "image/jpeg", []byte("content"), nil)
	env.putPhoto(t, 1, "keep/a.jpg", "image/jpeg", []byte("content"), nil)
	env.putPhoto(t, 1, "keep/b.jpg", "image/jpeg", []byte("content"), nil)
	env.putPhoto(t, 1, "keep/taken.jpg", "image/jpeg", []byte("content"), nil)
	if err := env.db.Create(&database.PhotoObject{ObjectID: "old/gone.jpg", ContentType: "image/jpeg", MD5Hash: "x", UserID: 1}).Error; err != nil {
		t.Fatalf("failed to create record: %v", err)
	}

	dirExists := func(path string) bool {
		var count int64
		env.db.Model(&database.PhotoDirectory{}).Where("path = ?", path).Count(&count)
		return count > 0
	}

	t.Run("last photo in directory", func(t *testing.T) {
		_, err := server.RenamePhoto(ctx, &proto.RenamePhotoRequest{SourceObjectId: "keep/a.jpg", DestinationObjectId: "new/a.jpg"})
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if env.objectExists(t, "keep/a.jpg") || env.photoRecordExists(t, "keep/a.jpg") {
			t.Errorf("expected source to be removed")
		}
		if !env.objectExists(t, "new/a.jpg") || !env.photoRecordExists(t, "new/a.jpg") {
			t.Errorf("expected destination to exist")
		}
		if !dirExists("keep") {
			t.Errorf("expected directory keep to remain as it still has photos")
		}
		if !dirExists("new") {
			t.Errorf("expected directory new to be created")
		}
	})

	t.Run("source directory becomes empty", func(t *testing.T) {
		if err := env.db.Where("object_id = ?", "old/gone.jpg").Delete(&database.PhotoObject{}).Error; err != nil {
			t.Fatalf("failed to delete record: %v", err)
		}
		_, err := server.RenamePhoto(ctx, &proto.RenamePhotoRequest{SourceObjectId: "old/a.jpg", DestinationObjectId: "new/b.jpg"})
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if dirExists("old") {
			t.Errorf("expected empty directory old to be removed")
		}
	})

	errorTests := []struct {
		name string
		src  string
		dst  string
		code codes.Code
	}{
		{"source not found", "none.jpg", "x.jpg", codes.NotFound},
		{"destination exists", "keep/b.jpg", "keep/taken.jpg", codes.AlreadyExists},
	}
	for _, test := range errorTests {
		t.Run(test.name, func(t *testing.T) {
			_, err := server.RenamePhoto(ctx, &proto.RenamePhotoRequest{SourceObjectId: test.src, DestinationObjectId: test.dst})
			assertGRPCError(t, err, test.code)
		})
	}
}

func TestDeletePhoto_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	ctx := contextWithUserID(1)
	env.putPhoto(t, 1, "dir/a.jpg", "image/jpeg", []byte("x"), nil)
	env.putPhoto(t, 1, "dir/b.jpg", "image/jpeg", []byte("x"), nil)
	if err := env.db.Create(&database.PhotoObject{ObjectID: "solo/gone.jpg", ContentType: "image/jpeg", MD5Hash: "x", UserID: 1}).Error; err != nil {
		t.Fatalf("failed to create record: %v", err)
	}
	if err := database.CreateOrRestorePhotoDirectory(env.db, "solo"); err != nil {
		t.Fatalf("failed to create directory: %v", err)
	}

	countDirs := func(path string) int64 {
		var count int64
		env.db.Model(&database.PhotoDirectory{}).Where("path = ?", path).Count(&count)
		return count
	}

	if _, err := server.DeletePhoto(ctx, &proto.DeletePhotoRequest{ObjectId: "dir/a.jpg"}); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if env.objectExists(t, "dir/a.jpg") || env.photoRecordExists(t, "dir/a.jpg") {
		t.Errorf("expected dir/a.jpg to be deleted")
	}
	if countDirs("dir") != 1 {
		t.Errorf("expected directory dir to remain")
	}

	if _, err := server.DeletePhoto(ctx, &proto.DeletePhotoRequest{ObjectId: "dir/b.jpg"}); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if countDirs("dir") != 0 {
		t.Errorf("expected empty directory dir to be deleted")
	}

	// Object missing in storage: the record is still deleted.
	if _, err := server.DeletePhoto(ctx, &proto.DeletePhotoRequest{ObjectId: "solo/gone.jpg"}); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if env.photoRecordExists(t, "solo/gone.jpg") {
		t.Errorf("expected solo/gone.jpg record to be deleted")
	}

	_, err := server.DeletePhoto(ctx, &proto.DeletePhotoRequest{ObjectId: "dir/a.jpg"})
	assertGRPCError(t, err, codes.NotFound)
}

func TestListDirectories_WithDatabase(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	for _, dir := range []string{"2023", "2024", "2024/01", "2024/02", "2024/02/x"} {
		if err := database.CreateOrRestorePhotoDirectory(env.db, dir); err != nil {
			t.Fatalf("failed to create directory: %v", err)
		}
	}

	tests := []struct {
		name      string
		prefix    string
		recursive bool
		expected  []string
	}{
		{"top level", "", false, []string{"2023", "2024"}},
		{"recursive", "", true, []string{"2023", "2024", "2024/01", "2024/02", "2024/02/x"}},
		{"prefix", "2024/", false, []string{"2024/01", "2024/02"}},
		{"prefix recursive", "2024/", true, []string{"2024/01", "2024/02", "2024/02/x"}},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			resp, err := server.ListDirectories(contextWithUserID(1), &proto.ListDirectoriesRequest{Prefix: test.prefix, Recursive: test.recursive})
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			got := resp.GetPrefixes()
			if len(got) != len(test.expected) {
				t.Fatalf("expected %v but got %v", test.expected, got)
			}
			for i := range got {
				if got[i] != test.expected[i] {
					t.Errorf("expected %v but got %v", test.expected, got)
					break
				}
			}
		})
	}
}

func TestUpdatePhotoMetadata_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	ctx := contextWithUserID(1)
	env.putPhoto(t, 1, "a/photo.jpg", "image/jpeg", []byte("content"), nil)
	if err := env.db.Create(&database.PhotoObject{ObjectID: "a/gone.jpg", ContentType: "image/jpeg", MD5Hash: "x", UserID: 1}).Error; err != nil {
		t.Fatalf("failed to create record: %v", err)
	}

	t.Run("content type and metadata", func(t *testing.T) {
		resp, err := server.UpdatePhotoMetadata(ctx, &proto.UpdatePhotoMetadataRequest{
			ObjectId:       "a/photo.jpg",
			ContentType:    "image/png",
			CustomMetadata: map[string]string{"note": "hello"},
		})
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if resp.GetPhoto().GetContentType() != "image/png" {
			t.Errorf("expected content type image/png but got %q", resp.GetPhoto().GetContentType())
		}
		attrs, err := env.gcs.Client().Bucket(testBucketName).Object("a/photo.jpg").Attrs(ctx)
		if err != nil {
			t.Fatalf("failed to read attributes: %v", err)
		}
		if attrs.Metadata["note"] != "hello" {
			t.Errorf("expected metadata note=hello but got %v", attrs.Metadata)
		}
		var record database.PhotoObject
		env.db.Where("object_id = ?", "a/photo.jpg").First(&record)
		if record.ContentType != "image/png" {
			t.Errorf("expected database content type image/png but got %q", record.ContentType)
		}
	})

	errorTests := []struct {
		name     string
		objectID string
		code     codes.Code
	}{
		{"not in database", "a/none.jpg", codes.NotFound},
		{"not in storage", "a/gone.jpg", codes.NotFound},
	}
	for _, test := range errorTests {
		t.Run(test.name, func(t *testing.T) {
			_, err := server.UpdatePhotoMetadata(ctx, &proto.UpdatePhotoMetadataRequest{ObjectId: test.objectID, ContentType: "image/png"})
			assertGRPCError(t, err, test.code)
		})
	}
}

func TestMarkdownLifecycle_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	ctx := contextWithUserID(1)
	original := "---\nsort_photos_in_chronological_order: true\n---\n# Trip\n"
	updated := "---\nsort_photos_in_chronological_order: false\n---\n# Trip 2\n"

	created, err := server.CreateMarkdown(ctx, &proto.CreateMarkdownRequest{Prefix: "trip/", Markdown: original})
	if err != nil {
		t.Fatalf("CreateMarkdown: unexpected error: %v", err)
	}
	if created.GetObjectId() != "trip/index.md" {
		t.Errorf("expected object ID trip/index.md but got %q", created.GetObjectId())
	}

	config := server.getDirectoryConfiguration(ctx, "trip/")
	if config == nil || !config.SortPhotosInChronologicalOrder {
		t.Errorf("expected directory configuration with chronological sort but got %+v", config)
	}

	got, err := server.GetMarkdown(ctx, &proto.GetMarkdownRequest{Prefix: "trip"})
	if err != nil {
		t.Fatalf("GetMarkdown: unexpected error: %v", err)
	}
	if got.GetMarkdown() != original {
		t.Errorf("expected markdown %q but got %q", original, got.GetMarkdown())
	}

	if _, err := server.UpdateMarkdown(ctx, &proto.UpdateMarkdownRequest{Prefix: "trip", Markdown: updated}); err != nil {
		t.Fatalf("UpdateMarkdown: unexpected error: %v", err)
	}
	got, err = server.GetMarkdown(ctx, &proto.GetMarkdownRequest{Prefix: "trip"})
	if err != nil {
		t.Fatalf("GetMarkdown after update: unexpected error: %v", err)
	}
	if got.GetMarkdown() != updated {
		t.Errorf("expected markdown %q but got %q", updated, got.GetMarkdown())
	}

	resp, err := server.DeleteMarkdown(ctx, &proto.DeleteMarkdownRequest{Prefix: "trip"})
	if err != nil {
		t.Fatalf("DeleteMarkdown: unexpected error: %v", err)
	}
	if !resp.GetSuccess() {
		t.Errorf("expected success")
	}
	if env.objectExists(t, "trip/index.md") {
		t.Errorf("expected trip/index.md to be deleted")
	}

	// The directory record remains, but the file is gone.
	_, err = server.GetMarkdown(ctx, &proto.GetMarkdownRequest{Prefix: "trip"})
	assertGRPCError(t, err, codes.NotFound)
	// Deleting an already deleted file still succeeds.
	if _, err := server.DeleteMarkdown(ctx, &proto.DeleteMarkdownRequest{Prefix: "trip"}); err != nil {
		t.Errorf("expected deleting a missing file to succeed but got %v", err)
	}
	if config := server.getDirectoryConfiguration(ctx, "trip/"); config != nil {
		t.Errorf("expected no directory configuration but got %+v", config)
	}
}

func TestGetDirectoryConfiguration_InvalidFrontmatter(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	env.putObject(t, "bad/index.md", "text/markdown", []byte("no frontmatter"), nil)

	if config := server.getDirectoryConfiguration(contextWithUserID(1), "bad"); config != nil {
		t.Errorf("expected nil configuration but got %+v", config)
	}
}

// lastSyncProgress returns the final progress message of a SyncDatabase run.
func lastSyncProgress(t *testing.T, stream *mockSyncDatabaseStream) *proto.SyncDatabaseProgress {
	t.Helper()
	if len(stream.sent) == 0 {
		t.Fatalf("expected progress messages")
	}
	last := stream.sent[len(stream.sent)-1]
	if !last.GetComplete() {
		t.Fatalf("expected the last message to be complete but got %v", last)
	}
	return last
}

func TestSyncDatabase_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	ctx := contextWithUserID(1)
	data := testJPEG(t)

	// In storage only: to be added. The WebP rendition is a derived asset.
	env.putObject(t, "new/a.jpg", "image/jpeg", data, nil)
	env.putObject(t, "new/a.webp", "image/webp", []byte("webp"), nil)
	// In both storage and database: kept.
	env.putPhoto(t, 1, "kept/b.jpg", "image/jpeg", data, nil)
	// In database only: to be removed with its directory.
	if err := env.db.Create(&database.PhotoObject{ObjectID: "stale/c.jpg", ContentType: "image/jpeg", MD5Hash: "x", UserID: 1}).Error; err != nil {
		t.Fatalf("failed to create record: %v", err)
	}
	if err := database.CreateOrRestorePhotoDirectory(env.db, "stale"); err != nil {
		t.Fatalf("failed to create directory: %v", err)
	}

	stream := newMockSyncDatabaseStream(ctx)
	if err := server.SyncDatabase(&proto.SyncDatabaseRequest{}, stream); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	last := lastSyncProgress(t, stream)
	if last.GetAdded() != 1 {
		t.Errorf("expected 1 added but got %d", last.GetAdded())
	}
	if last.GetRemoved() != 1 {
		t.Errorf("expected 1 removed but got %d", last.GetRemoved())
	}
	if !env.photoRecordExists(t, "new/a.jpg") {
		t.Errorf("expected new/a.jpg to be added")
	}
	if env.photoRecordExists(t, "new/a.webp") {
		t.Errorf("expected derived new/a.webp not to be added")
	}
	if env.photoRecordExists(t, "stale/c.jpg") {
		t.Errorf("expected stale/c.jpg to be removed")
	}
	var dirCount int64
	env.db.Model(&database.PhotoDirectory{}).Where("path = ?", "stale").Count(&dirCount)
	if dirCount != 0 {
		t.Errorf("expected empty directory stale to be removed")
	}

	// A second run with metadata refresh generates missing WebP renditions.
	stream = newMockSyncDatabaseStream(ctx)
	if err := server.SyncDatabase(&proto.SyncDatabaseRequest{UpdateMetadata: true}, stream); err != nil {
		t.Fatalf("unexpected error with metadata refresh: %v", err)
	}
	last = lastSyncProgress(t, stream)
	if last.GetAdded() != 0 || last.GetRemoved() != 0 {
		t.Errorf("expected nothing added or removed but got %v", last)
	}
	if !env.objectExists(t, "kept/b.webp") {
		t.Errorf("expected WebP rendition kept/b.webp to be generated")
	}
	var kept database.PhotoObject
	env.db.Where("object_id = ?", "kept/b.jpg").First(&kept)
	if kept.WebpObjectID == nil || *kept.WebpObjectID != "kept/b.webp" {
		t.Errorf("expected webp_object_id kept/b.webp but got %v", kept.WebpObjectID)
	}
	var sawMetadataPhase bool
	for _, msg := range stream.sent {
		if msg.GetPhase() == proto.SyncDatabaseProgress_PHASE_METADATA {
			sawMetadataPhase = true
		}
	}
	if !sawMetadataPhase {
		t.Errorf("expected metadata phase progress messages")
	}
}

func TestSyncDatabase_RemovesDerivedRecords(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	ctx := contextWithUserID(1)
	env.putPhoto(t, 1, "d/a.jpg", "image/jpeg", []byte("x"), nil)
	env.putPhoto(t, 1, "d/a.webp", "image/webp", []byte("x"), nil)

	stream := newMockSyncDatabaseStream(ctx)
	if err := server.SyncDatabase(&proto.SyncDatabaseRequest{}, stream); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if env.photoRecordExists(t, "d/a.webp") {
		t.Errorf("expected derived record d/a.webp to be removed")
	}
	if !env.photoRecordExists(t, "d/a.jpg") {
		t.Errorf("expected d/a.jpg to be kept")
	}
	if removed := lastSyncProgress(t, stream).GetRemoved(); removed != 1 {
		t.Errorf("expected 1 removed but got %d", removed)
	}
}

func TestUpdateWebp_WithFakeGCS(t *testing.T) {
	env := newTestEnv(t)
	server := env.library()
	ctx := contextWithUserID(1)
	env.putPhoto(t, 1, "w/a.jpg", "image/jpeg", testJPEG(t), nil)
	env.putPhoto(t, 1, "w/broken.jpg", "image/jpeg", []byte("not an image"), nil)
	if err := env.db.Create(&database.PhotoObject{ObjectID: "w/gone.jpg", ContentType: "image/jpeg", MD5Hash: "x", UserID: 1}).Error; err != nil {
		t.Fatalf("failed to create record: %v", err)
	}
	// In storage only: handled by the GCS pass.
	env.putObject(t, "w/storage_only.jpg", "image/jpeg", testJPEG(t), nil)

	stream := newMockUpdateWebpStream(ctx)
	if err := server.UpdateWebp(&proto.UpdateWebpRequest{}, stream); err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	summary := stream.sent[len(stream.sent)-1]
	if !summary.GetComplete() {
		t.Fatalf("expected the last message to be complete but got %v", summary)
	}
	// One progress message per processed object, then the summary.
	if len(stream.sent) != 5 {
		t.Errorf("expected 4 progress messages and a summary but got %d messages", len(stream.sent))
	}
	for i, msg := range stream.sent {
		if msg.GetTotal() != 4 {
			t.Errorf("message %d: expected total 4 but got %d", i, msg.GetTotal())
		}
		if !msg.GetComplete() && msg.GetProcessed() != uint32(i+1) {
			t.Errorf("message %d: expected processed %d but got %d", i, i+1, msg.GetProcessed())
		}
	}
	if summary.GetGenerated() != 2 {
		t.Errorf("expected 2 generated but got %d", summary.GetGenerated())
	}
	if summary.GetGenerated()+summary.GetSkipped()+summary.GetFailed() != 4 {
		t.Errorf("expected generated+skipped+failed to be 4 but got %v", summary)
	}
	for _, id := range []string{"w/a.webp", "w/storage_only.webp"} {
		if !env.objectExists(t, id) {
			t.Errorf("expected %s to be generated", id)
		}
	}
	var record database.PhotoObject
	env.db.Where("object_id = ?", "w/a.jpg").First(&record)
	if record.WebpObjectID == nil || *record.WebpObjectID != "w/a.webp" {
		t.Errorf("expected webp_object_id w/a.webp but got %v", record.WebpObjectID)
	}
}
