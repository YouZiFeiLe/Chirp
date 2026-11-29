package httpapi

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func completeDeliveryFixture(t testing.TB, f *attachmentAPIFixture, id string, data []byte, recipients []string) {
	t.Helper()
	digest := sha256.Sum256(data)
	body, _ := json.Marshal(map[string]any{"id": id, "entry_id": f.entries[0].EntryID, "ciphertext_size": len(data), "ciphertext_sha256": hex.EncodeToString(digest[:]), "recipients": recipients})
	f.request(t, 0, "POST", strings.TrimSuffix(f.base(""), "/"), body, 201)
	for offset, index := 0, 0; offset < len(data); index++ {
		end := min(offset+int(store.AttachmentChunkBytes), len(data))
		f.request(t, 0, "PUT", f.base(id)+"/chunks/"+strconv.Itoa(index), data[offset:end], 204)
		offset = end
	}
	f.request(t, 0, "POST", f.base(id)+"/complete", nil, 200)
}

func TestAttachmentReceiptsDeleteOnlyAfterEveryOriginalRecipient(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("9", 32)
	data := bytes.Repeat([]byte{0x8c}, int(store.AttachmentChunkBytes)+37)
	completeDeliveryFixture(t, f, id, data, []string{f.entries[1].Identity(), f.entries[2].Identity()})
	digest := sha256.Sum256(data)
	receipt, _ := json.Marshal(map[string]string{"ciphertext_sha256": hex.EncodeToString(digest[:])})
	f.request(t, 1, "POST", f.base(id)+"/received", []byte(`{"ciphertext_sha256":"`+strings.Repeat("0", 64)+`"}`), 400)
	// The owner already has a local copy and cannot acknowledge for a peer.
	f.request(t, 0, "POST", f.base(id)+"/received", receipt, 200)
	f.request(t, 1, "POST", f.base(id)+"/received", receipt, 200)
	f.request(t, 1, "POST", f.base(id)+"/received", receipt, 200)
	if _, err := os.Stat(filepath.Join(f.root, id, "ciphertext")); err != nil {
		t.Fatal("deleted before last recipient", err)
	}
	f.request(t, 2, "GET", f.base(id)+"/chunks/0", nil, 200)
	response := f.request(t, 2, "POST", f.base(id)+"/received", receipt, 200)
	var state attachmentResponse
	if err := json.Unmarshal(response.Body.Bytes(), &state); err != nil || state.State != store.AttachmentDelivered {
		t.Fatal(state, err)
	}
	if _, err := os.Stat(filepath.Join(f.root, id)); !os.IsNotExist(err) {
		t.Fatal("ciphertext retained after all receipts", err)
	}
	// A lost last receipt response and a lost complete response remain retryable.
	f.request(t, 2, "POST", f.base(id)+"/received", receipt, 200)
	f.request(t, 0, "POST", f.base(id)+"/complete", nil, 200)
	f.request(t, 1, "GET", f.base(id)+"/chunks/0", nil, 410)
}

func TestAttachmentConfirmedDisconnectCannotRejoinOldDelivery(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("8", 32)
	data := bytes.Repeat([]byte{1}, 32)
	completeDeliveryFixture(t, f, id, data, []string{f.entries[1].Identity()})
	f.disconnects[1]()
	f.files.feed.mu.Lock()
	f.files.feed.disconnected[f.entries[1].Identity()] = time.Now().Add(-attachmentDisconnectGrace - time.Second)
	f.files.feed.mu.Unlock()
	_, disconnect, err := f.files.connect(context.Background(), f.entries[1].Identity())
	if err != nil {
		t.Fatal(err)
	}
	defer disconnect()
	f.request(t, 1, "GET", f.base(id), nil, 404)
	if _, err := os.Stat(filepath.Join(f.root, id)); !os.IsNotExist(err) {
		t.Fatal("disconnected recipient retained server copy", err)
	}
	// A new file may target the new online interval; the previous one stays lost.
	next := strings.Repeat("7", 32)
	completeDeliveryFixture(t, f, next, data, []string{f.entries[1].Identity()})
	f.request(t, 1, "GET", f.base(next)+"/chunks/0", nil, 200)
	f.request(t, 1, "GET", f.base(id), nil, 404)
}

func TestAttachmentNotOnlineAtReservationCannotDownloadAfterConnecting(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	f.disconnects[1]()
	f.files.feed.mu.Lock()
	delete(f.files.feed.disconnected, f.entries[1].Identity())
	f.files.feed.mu.Unlock()
	id := strings.Repeat("6", 32)
	completeDeliveryFixture(t, f, id, make([]byte, 32), []string{f.entries[1].Identity()})
	_, disconnect, err := f.files.connect(context.Background(), f.entries[1].Identity())
	if err != nil {
		t.Fatal(err)
	}
	defer disconnect()
	f.request(t, 1, "GET", f.base(id), nil, 404)
	if _, err := os.Stat(filepath.Join(f.root, id)); !os.IsNotExist(err) {
		t.Fatal("empty audience retained ciphertext", err)
	}
}

func TestAttachmentDisconnectDuringUploadEndsEligibilityBeforeCompletion(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("4", 32)
	data := make([]byte, 32)
	f.create(t, id, data)
	f.disconnects[1]()
	f.files.feed.mu.Lock()
	f.files.feed.disconnected[f.entries[1].Identity()] = time.Now().Add(-attachmentDisconnectGrace - time.Second)
	f.files.feed.mu.Unlock()
	if err := f.files.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	f.request(t, 0, "PUT", f.base(id)+"/chunks/0", data, 204)
	response := f.request(t, 0, "POST", f.base(id)+"/complete", nil, 200)
	var state attachmentResponse
	if err := json.Unmarshal(response.Body.Bytes(), &state); err != nil || state.State != store.AttachmentDelivered {
		t.Fatal(state, err)
	}
	_, disconnect, err := f.files.connect(context.Background(), f.entries[1].Identity())
	if err != nil {
		t.Fatal(err)
	}
	defer disconnect()
	f.request(t, 1, "GET", f.base(id), nil, 404)
	if _, err := os.Stat(filepath.Join(f.root, id)); !os.IsNotExist(err) {
		t.Fatal("abandoned upload retained ciphertext", err)
	}
}

func TestAttachmentRestartRetiresOldDeliveryAndReapsCiphertext(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	completeID, partialID := strings.Repeat("2", 32), strings.Repeat("3", 32)
	data := make([]byte, 32)
	completeDeliveryFixture(t, f, completeID, data, []string{f.entries[1].Identity()})
	f.create(t, partialID, data)
	f.request(t, 0, "PUT", f.base(partialID)+"/chunks/0", data, 204)
	if err := f.files.Close(); err != nil {
		t.Fatal(err)
	}
	fresh, err := NewAttachmentStorage(f.db, f.root)
	if err != nil {
		t.Fatal(err)
	}
	f.files = fresh // Existing fixture cleanup now owns the reopened storage.
	for _, id := range []string{completeID, partialID} {
		a, err := f.db.Attachment(context.Background(), f.members[0], store.DefaultRoomID, f.entries[0].EntryID, id)
		if err != nil {
			t.Fatal(err)
		}
		expected := store.AttachmentCancelled
		if id == completeID {
			expected = store.AttachmentDelivered
		}
		if a.State != expected {
			t.Fatal("restart retained old transfer", a)
		}
	}
	_, disconnect, err := fresh.connect(context.Background(), f.entries[1].Identity())
	if err != nil {
		t.Fatal(err)
	}
	defer disconnect()
	if _, err := f.db.Attachment(context.Background(), f.members[1], store.DefaultRoomID, f.entries[1].EntryID, completeID); err == nil {
		t.Fatal("reconnect restored old delivery")
	}
	entries, err := os.ReadDir(f.root)
	if err != nil || len(entries) != 0 {
		t.Fatal("restart left ciphertext", entries, err)
	}
}

type revokingAttachmentResponse struct {
	*httptest.ResponseRecorder
	revoke func()
}

func (w *revokingAttachmentResponse) Write(p []byte) (int, error) {
	n, err := w.ResponseRecorder.Write(p)
	if w.revoke != nil {
		revoke := w.revoke
		w.revoke = nil
		revoke()
	}
	return n, err
}

func (f *attachmentAPIFixture) downloadWithChange(id string, afterFirstWrite func()) *httptest.ResponseRecorder {
	r := httptest.NewRequest("GET", f.base(id)+"/chunks/0", nil)
	r.Header.Set("Authorization", "Bearer "+f.tokens[1])
	r.Header.Set("X-Chirp-Entry", f.entries[1].EntryID)
	w := &revokingAttachmentResponse{ResponseRecorder: httptest.NewRecorder(), revoke: afterFirstWrite}
	f.handler.ServeHTTP(w, r)
	return w.ResponseRecorder
}

func TestAttachmentDownloadRangesAreRelativeToTheChunk(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("b", 32)
	data := make([]byte, store.AttachmentChunkBytes+37)
	for i := range data {
		data[i] = byte(i % 251)
	}
	completeDeliveryFixture(t, f, id, data, []string{f.entries[1].Identity()})
	chunk := data[store.AttachmentChunkBytes:]
	request := func(index, header string) *http.Request {
		r := httptest.NewRequest("GET", f.base(id)+"/chunks/"+index, nil)
		r.Header.Set("Authorization", "Bearer "+f.tokens[1])
		r.Header.Set("X-Chirp-Entry", f.entries[1].EntryID)
		r.Header.Set("Range", header)
		return r
	}
	for _, tc := range []struct {
		name, header, contentRange string
		status                     int
		want                       []byte
	}{
		{"whole chunk", "", "", 200, chunk},
		{"closed", "bytes=5-12", "bytes 5-12/37", 206, chunk[5:13]},
		{"clamped end", "bytes=30-99", "bytes 30-36/37", 206, chunk[30:]},
		{"open end", "bytes=12-", "bytes 12-36/37", 206, chunk[12:]},
		{"suffix", "bytes=-7", "bytes 30-36/37", 206, chunk[30:]},
		{"past end", "bytes=37-40", "bytes */37", 416, nil},
		{"reversed", "bytes=14-7", "bytes */37", 416, nil},
		{"unknown unit", "items=1-2", "", 200, chunk},
		{"multiple ranges", "bytes=1-2,5-6", "", 200, chunk},
	} {
		t.Run(tc.name, func(t *testing.T) {
			w := httptest.NewRecorder()
			f.handler.ServeHTTP(w, request("1", tc.header))
			if w.Code != tc.status || w.Header().Get("Content-Range") != tc.contentRange ||
				(tc.want != nil && (!bytes.Equal(w.Body.Bytes(), tc.want) || w.Header().Get("Content-Length") != strconv.Itoa(len(tc.want)))) {
				t.Errorf("Range %q: status %d, Content-Range %q, body length %d", tc.header, w.Code, w.Header().Get("Content-Range"), w.Body.Len())
			}
		})
	}

	w := &revokingAttachmentResponse{ResponseRecorder: httptest.NewRecorder(), revoke: func() {
		if err := f.db.LeaveRoom(context.Background(), f.members[1], store.DefaultRoomID, f.entries[1].EntryID); err != nil {
			t.Fatal(err)
		}
	}}
	f.handler.ServeHTTP(w, request("0", "bytes=100-200000"))
	if w.Code != 206 || !bytes.Equal(w.Body.Bytes(), data[100:100+64*1024]) {
		t.Fatalf("revoked range: status %d, body length %d", w.Code, w.Body.Len())
	}
}

func TestLargeAttachmentDownloadStillChecksAuthorizationEvery64KiB(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("5", 32)
	data := make([]byte, store.AttachmentChunkBytes)
	completeDeliveryFixture(t, f, id, data, []string{f.entries[1].Identity()})
	w := f.downloadWithChange(id, func() {
		if err := f.db.LeaveRoom(context.Background(), f.members[1], store.DefaultRoomID, f.entries[1].EntryID); err != nil {
			t.Fatal(err)
		}
	})
	if w.Body.Len() != 64*1024 {
		t.Fatal("revocation leaked remaining large block", w.Body.Len())
	}
}

func TestDownloadStopsWhenAuthorityBecomesUnavailable(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("9", 32)
	completeDeliveryFixture(t, f, id, make([]byte, store.AttachmentChunkBytes), []string{f.entries[1].Identity()})
	w := f.downloadWithChange(id, func() {
		if err := f.db.Close(); err != nil {
			t.Fatal(err)
		}
	})
	if w.Body.Len() != 64*1024 {
		t.Fatal("continued after losing authority", w.Body.Len())
	}
}

func TestDownloadRechecksExpiryAfterASlowWrite(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("4", 32)
	completeDeliveryFixture(t, f, id, make([]byte, store.AttachmentChunkBytes), []string{f.entries[1].Identity()})
	db, err := sql.Open("sqlite", f.db.Path())
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	deadline := time.Now().Truncate(time.Second).Add(2 * time.Second)
	if _, err = db.Exec("UPDATE room_attachments SET expires_at=? WHERE id=?", deadline.Unix(), id); err != nil {
		t.Fatal(err)
	}
	w := f.downloadWithChange(id, func() {
		// No database write or process notification at the deadline.
		time.Sleep(time.Until(deadline) + 20*time.Millisecond)
	})
	if w.Body.Len() != 64*1024 {
		t.Fatal("sent bytes after delivery expired", w.Body.Len())
	}
}

func TestDownloadStopsAfterIndependentDatabaseChange(t *testing.T) {
	for _, tc := range []struct {
		name  string
		query string
		key   string
	}{
		{"bearer rotation with same entry", "UPDATE members SET credential_hash=randomblob(32) WHERE id=?", "member"},
		{"admission expiry", "UPDATE room_admissions SET expires_at=unixepoch() WHERE member_id=?", "member"},
		{"login expiry", "UPDATE members SET credential_expires_at=unixepoch() WHERE id=?", "member"},
		{"skipped recipient", "UPDATE attachment_recipients SET state='skipped' WHERE identity=?", "identity"},
		{"object expiry", "UPDATE room_attachments SET expires_at=unixepoch() WHERE id=?", "object"},
		{"terminal object", "UPDATE room_attachments SET state='delivered' WHERE id=?", "object"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := newAttachmentAPIFixture(t)
			id := strings.Repeat("8", 32)
			completeDeliveryFixture(t, f, id, make([]byte, store.AttachmentChunkBytes), []string{f.entries[1].Identity()})
			external, err := sql.Open("sqlite", f.db.Path())
			if err != nil {
				t.Fatal(err)
			}
			defer external.Close()
			w := f.downloadWithChange(id, func() {
				keys := map[string]string{"member": f.members[1].ID, "identity": f.entries[1].Identity(), "object": id}
				result, err := external.Exec(tc.query, keys[tc.key])
				if err != nil {
					t.Fatal(err)
				}
				if n, _ := result.RowsAffected(); n != 1 {
					t.Fatal("expected one external change", n)
				}
			})
			if w.Code != 200 || w.Body.Len() != 64*1024 {
				t.Fatalf("status %d, wrote %d bytes", w.Code, w.Body.Len())
			}
		})
	}
}

func TestDownloadChecksLiveConnectionGraceBeforeEachWrite(t *testing.T) {
	for _, tc := range []struct {
		name string
		age  time.Duration
		want int
	}{
		{"within grace", 0, int(store.AttachmentChunkBytes)},
		{"grace elapsed", attachmentDisconnectGrace, 64 * 1024},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := newAttachmentAPIFixture(t)
			id := strings.Repeat("3", 32)
			identity := f.entries[1].Identity()
			completeDeliveryFixture(t, f, id, make([]byte, store.AttachmentChunkBytes), []string{identity})
			w := f.downloadWithChange(id, func() {
				f.disconnects[1]()
				f.files.feed.mu.Lock()
				f.files.feed.disconnected[identity] = time.Now().Add(-tc.age)
				f.files.feed.mu.Unlock()
			})
			if w.Body.Len() != tc.want {
				t.Fatalf("got %d bytes, want %d", w.Body.Len(), tc.want)
			}
		})
	}
}
