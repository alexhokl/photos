package internal

import (
	"context"
	"path/filepath"
	"testing"

	"github.com/alexhokl/photos/database"
	"github.com/fsouza/fake-gcs-server/fakestorage"
	"gorm.io/driver/sqlite"
	"gorm.io/gorm"
	"gorm.io/gorm/logger"
)

const testBucketName = "test-bucket"

// testEnv bundles an in-process fake GCS server and a SQLite database for
// tests of the gRPC servers that read and write GCS objects.
type testEnv struct {
	gcs *fakestorage.Server
	db  *gorm.DB
}

// newTestEnv starts a fake GCS server with an empty test bucket and opens a
// migrated SQLite database in a temporary directory.
func newTestEnv(t *testing.T) *testEnv {
	t.Helper()
	gcs, err := fakestorage.NewServerWithOptions(fakestorage.Options{NoListener: true})
	if err != nil {
		t.Fatalf("failed to start fake GCS server: %v", err)
	}
	t.Cleanup(gcs.Stop)
	gcs.CreateBucketWithOpts(fakestorage.CreateBucketOpts{Name: testBucketName})

	db, err := gorm.Open(sqlite.Open(filepath.Join(t.TempDir(), "test.db")), &gorm.Config{
		Logger: logger.Default.LogMode(logger.Silent),
	})
	if err != nil {
		t.Fatalf("failed to open test database: %v", err)
	}
	if err := database.AutoMigrate(db); err != nil {
		t.Fatalf("failed to migrate database: %v", err)
	}
	return &testEnv{gcs: gcs, db: db}
}

func (e *testEnv) library() *LibraryServer {
	return &LibraryServer{DB: e.db, GCSClient: e.gcs.Client(), BucketName: testBucketName, WebPQuality: 80}
}

func (e *testEnv) bytes() *BytesServer {
	return &BytesServer{DB: e.db, GCSClient: e.gcs.Client(), BucketName: testBucketName, WebPQuality: 80}
}

// putObject stores an object in the fake bucket.
func (e *testEnv) putObject(t *testing.T, objectID, contentType string, content []byte, metadata map[string]string) {
	t.Helper()
	e.gcs.CreateObject(fakestorage.Object{
		ObjectAttrs: fakestorage.ObjectAttrs{
			BucketName:  testBucketName,
			Name:        objectID,
			ContentType: contentType,
			Metadata:    metadata,
		},
		Content: content,
	})
}

// putPhoto stores an object in the fake bucket and records it in the
// database for the given user, creating its directory entry.
func (e *testEnv) putPhoto(t *testing.T, userID uint, objectID, contentType string, content []byte, metadata map[string]string) *database.PhotoObject {
	t.Helper()
	e.putObject(t, objectID, contentType, content, metadata)
	photo := &database.PhotoObject{ObjectID: objectID, ContentType: contentType, MD5Hash: "md5", UserID: userID}
	if err := database.CreateOrRestorePhotoObject(e.db, photo); err != nil {
		t.Fatalf("failed to create photo record: %v", err)
	}
	if dir := ExtractDirectoryFromPath(objectID); dir != "" {
		if err := database.CreateOrRestorePhotoDirectory(e.db, dir); err != nil {
			t.Fatalf("failed to create directory record: %v", err)
		}
	}
	return photo
}

// objectExists reports whether an object is in the fake bucket.
func (e *testEnv) objectExists(t *testing.T, objectID string) bool {
	t.Helper()
	_, err := e.gcs.Client().Bucket(testBucketName).Object(objectID).Attrs(context.Background())
	return err == nil
}

// photoRecordExists reports whether a non-deleted photo record exists.
func (e *testEnv) photoRecordExists(t *testing.T, objectID string) bool {
	t.Helper()
	var count int64
	if err := e.db.Model(&database.PhotoObject{}).Where("object_id = ?", objectID).Count(&count).Error; err != nil {
		t.Fatalf("failed to count photo records: %v", err)
	}
	return count > 0
}
