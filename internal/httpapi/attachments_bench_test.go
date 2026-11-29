package httpapi

import (
	"database/sql"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

// Count the bytes passed to the transport without buffering a second copy.
type downloadSink struct {
	header http.Header
	status int
	bytes  int
}

func (w *downloadSink) Header() http.Header  { return w.header }
func (w *downloadSink) WriteHeader(code int) { w.status = code }
func (w *downloadSink) Write(p []byte) (int, error) {
	w.bytes += len(p)
	return len(p), nil
}

func BenchmarkAttachmentChunkDownload(b *testing.B) {
	f := newAttachmentAPIFixture(b)
	id := strings.Repeat("2", 32)
	completeDeliveryFixture(b, f, id, make([]byte, store.AttachmentChunkBytes), []string{f.entries[1].Identity()})
	// Keep the fixture valid for long benchmark runs without timing heartbeats.
	db, err := sql.Open("sqlite", f.db.Path())
	if err != nil {
		b.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec("UPDATE room_admissions SET expires_at=(SELECT credential_expires_at FROM members WHERE members.id=room_admissions.member_id)"); err != nil {
		b.Fatal(err)
	}
	path := f.base(id) + "/chunks/0"
	b.SetBytes(store.AttachmentChunkBytes)
	b.ReportAllocs()
	for b.Loop() {
		r := httptest.NewRequest(http.MethodGet, path, nil)
		r.Header.Set("Authorization", "Bearer "+f.tokens[1])
		r.Header.Set("X-Chirp-Entry", f.entries[1].EntryID)
		w := &downloadSink{header: make(http.Header), status: http.StatusOK}
		f.handler.ServeHTTP(w, r)
		if w.status != http.StatusOK || int64(w.bytes) != store.AttachmentChunkBytes {
			b.Fatalf("status %d, bytes %d", w.status, w.bytes)
		}
	}
}
