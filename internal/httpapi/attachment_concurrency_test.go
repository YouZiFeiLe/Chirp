package httpapi

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func TestAttachmentPartialReconcileNotifiesCommittedChanges(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	for _, digit := range []string{"a", "b"} {
		f.create(t, strings.Repeat(digit, 32), make([]byte, 32))
	}
	db, err := sql.Open("sqlite", f.db.Path())
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	// Fail the second transition regardless of SQLite's row order.
	if _, err := db.Exec(`UPDATE room_attachments SET updated_at=0;
		CREATE TRIGGER fail_second_pause BEFORE UPDATE OF state ON room_attachments
		WHEN NEW.state='paused' AND EXISTS (SELECT 1 FROM room_attachments WHERE state='paused')
		BEGIN SELECT RAISE(ABORT,'second pause failed'); END;`); err != nil {
		t.Fatal(err)
	}
	feed := f.files.feed
	before, wake := feed.snapshot(store.DefaultRoomID)
	if err := f.files.reconcile(t.Context()); err == nil || !strings.Contains(err.Error(), "second pause failed") {
		t.Fatalf("expected the maintenance error, got %v", err)
	}
	select {
	case <-wake:
	default:
		t.Fatal("committed change did not wake the catalog")
	}
	check := func(want int) {
		t.Helper()
		var paused int
		if err := db.QueryRow("SELECT count(*) FROM room_attachments WHERE state='paused'").Scan(&paused); err != nil {
			t.Fatal(err)
		}
		if paused != want || feed.currentRevision(store.DefaultRoomID) != before+uint64(want) {
			t.Fatalf("paused=%d revision=%d, want %d committed changes", paused, feed.currentRevision(store.DefaultRoomID), want)
		}
	}
	check(1)
	if _, err := db.Exec("DROP TRIGGER fail_second_pause"); err != nil {
		t.Fatal(err)
	}
	if err := f.files.reconcile(t.Context()); err != nil {
		t.Fatal(err)
	}
	check(2)
}

func TestAttachmentSlowDownloadAllowsOtherRoomAndDefersReclaim(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	ctx := t.Context()
	id := strings.Repeat("a", 32)
	data := bytes.Repeat([]byte{7}, 128<<10)
	completeDeliveryFixture(t, f, id, data, []string{f.entries[1].Identity()})
	room, err := f.db.CreateRoom(ctx, "other")
	if err != nil {
		t.Fatal(err)
	}
	entry, err := f.db.JoinRoom(ctx, f.members[2], room.RoomID, 2, 0)
	if err != nil {
		t.Fatal(err)
	}
	f.entries[2] = entry
	second := "aa" + strings.Repeat("b", 30)
	base := "/v1/rooms/" + room.RoomID + "/attachments"
	digest := sha256.Sum256(data)
	body, _ := json.Marshal(map[string]any{"id": second, "entry_id": entry.EntryID,
		"ciphertext_size": len(data), "ciphertext_sha256": hex.EncodeToString(digest[:])})
	reuse := bytes.Replace(body, []byte(second), []byte(id), 1)
	receipt, _ := json.Marshal(map[string]string{"ciphertext_sha256": hex.EncodeToString(digest[:])})
	path := filepath.Join(f.root, id, "ciphertext")
	db, err := sql.Open("sqlite", f.db.Path())
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	w := f.downloadWithChange(id, func() {
		// While the first response is still open, a different room can create
		// and upload. A receipt for the first object retires it immediately.
		f.request(t, 2, "POST", base, body, 201)
		f.request(t, 2, "PUT", base+"/"+second+"/chunks/0", data, 204)
		f.request(t, 1, "POST", f.base(id)+"/received", receipt, 200)
		rev := f.files.feed.currentRevision(store.DefaultRoomID)
		f.request(t, 1, "POST", f.base(id)+"/received", receipt, 200)
		if f.files.feed.currentRevision(store.DefaultRoomID) != rev {
			t.Fatal("duplicate receipt woke the entire room")
		}
		// Let the tombstone expire before the old reader releases its file.
		if _, err := db.Exec("UPDATE room_attachments SET terminal_at=1 WHERE id=?", id); err != nil {
			t.Fatal(err)
		}
		other := f.files.feed.currentRevision(room.RoomID)
		if err := f.files.reap(ctx, slog.Default()); err != nil {
			t.Fatal(err)
		}
		if f.files.feed.currentRevision(store.DefaultRoomID) != rev+1 || f.files.feed.currentRevision(room.RoomID) != other {
			t.Fatal("reaping must wake only the room that lost a catalog entry")
		}
		f.request(t, 2, "POST", base, reuse, 429)
		if _, err := os.Stat(path); err != nil {
			t.Fatal("removed an open file before the reader drained", err)
		}
	})
	if w.Code != http.StatusOK || w.Body.Len() != 64<<10 {
		t.Fatalf("retired download must stop at the next check, status=%d bytes=%d", w.Code, w.Body.Len())
	}
	if _, err := os.Stat(path); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("last reader did not reclaim retired ciphertext", err)
	}
	// A stale cleanup hint must never delete the new owner's upload.
	f.request(t, 2, "POST", base, reuse, 201)
	f.request(t, 2, "PUT", base+"/"+id+"/chunks/0", data, 204)
	if err := f.files.discard(ctx, id); err != nil {
		t.Fatal(err)
	}
	for _, object := range []string{id, second} {
		if got, err := os.ReadFile(filepath.Join(f.root, object, "ciphertext")); err != nil || !bytes.Equal(got, data) {
			t.Fatal("other room lost its upload", err)
		}
	}
	if len(f.files.inUse) != 0 {
		t.Fatal("idle objects retained in the registry")
	}
}

func TestAttachmentCleanupRetriesAfterNotification(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	var changed []store.Attachment
	for _, digit := range []string{"a", "b"} {
		id := strings.Repeat(digit, 32)
		data := make([]byte, 32)
		f.create(t, id, data)
		f.request(t, 0, "PUT", f.base(id)+"/chunks/0", data, 204)
		a, err := f.db.SetAttachmentState(t.Context(), f.members[0], store.DefaultRoomID, f.entries[0].EntryID, id, store.AttachmentCancelled)
		if err != nil {
			t.Fatal(err)
		}
		changed = append(changed, a)
	}
	before := f.files.feed.currentRevision(store.DefaultRoomID)
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if err := f.files.applyDeliveryChanges(ctx, changed); !errors.Is(err, context.Canceled) {
		t.Fatalf("cleanup error was lost: %v", err)
	}
	if f.files.feed.currentRevision(store.DefaultRoomID) != before+1 {
		t.Fatal("expected one notification for both committed changes")
	}
	if err := f.files.reap(t.Context(), slog.Default()); err != nil {
		t.Fatal(err)
	}
	for _, a := range changed {
		if _, err := os.Stat(filepath.Join(f.root, a.ID)); !errors.Is(err, os.ErrNotExist) {
			t.Fatal("sweep did not retry cleanup", err)
		}
	}
}

func TestAttachmentWritersSerializeOnlyTheSameObject(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("a", 32)
	other := "aa" + strings.Repeat("b", 30)
	data := bytes.Repeat([]byte{3}, 32)
	f.create(t, id, data)
	f.create(t, other, data)
	path := f.base(id) + "/chunks/0"
	body := &attachmentRevokingReader{data: bytes.NewReader(data), revoke: func() {
		f.request(t, 0, "PUT", path, data, 429)
		f.request(t, 0, "POST", f.base(id)+"/complete", nil, 429)
		f.request(t, 0, "PUT", f.base(other)+"/chunks/0", data, 204)
	}}
	r := httptest.NewRequest("PUT", path, body)
	r.ContentLength = int64(len(data))
	r.Header.Set("Authorization", "Bearer "+f.tokens[0])
	r.Header.Set("X-Chirp-Entry", f.entries[0].EntryID)
	r.Header.Set("Content-Type", "application/octet-stream")
	w := httptest.NewRecorder()
	f.handler.ServeHTTP(w, r)
	if w.Code != 204 {
		t.Fatal(w.Code, w.Body.String())
	}
	for _, object := range []string{id, other} {
		f.request(t, 0, "POST", f.base(object)+"/complete", nil, 200)
	}
}
