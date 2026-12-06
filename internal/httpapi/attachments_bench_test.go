package httpapi

import (
	"database/sql"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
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
	if w.status == 0 {
		w.WriteHeader(http.StatusOK)
	}
	w.bytes += len(p)
	return len(p), nil
}

func benchmarkDownloadFixture(b *testing.B) (*attachmentAPIFixture, string) {
	b.Helper()
	f := newAttachmentAPIFixture(b)
	id := strings.Repeat("2", 32)
	completeDeliveryFixture(b, f, id, make([]byte, store.AttachmentChunkBytes), []string{f.entries[1].Identity(), f.entries[2].Identity()})
	// Keep the fixture valid for long benchmark runs without timing heartbeats.
	db, err := sql.Open("sqlite", f.db.Path())
	if err != nil {
		b.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec("UPDATE room_admissions SET expires_at=(SELECT credential_expires_at FROM members WHERE members.id=room_admissions.member_id)"); err != nil {
		b.Fatal(err)
	}
	return f, f.base(id) + "/chunks/0"
}

func BenchmarkAttachmentChunkDownload(b *testing.B) {
	f, path := benchmarkDownloadFixture(b)
	b.SetBytes(store.AttachmentChunkBytes)
	b.ReportAllocs()
	for b.Loop() {
		r := httptest.NewRequest(http.MethodGet, path, nil)
		r.Header.Set("Authorization", "Bearer "+f.tokens[1])
		r.Header.Set("X-Chirp-Entry", f.entries[1].EntryID)
		w := &downloadSink{header: make(http.Header)}
		f.handler.ServeHTTP(w, r)
		if w.status != http.StatusOK || int64(w.bytes) != store.AttachmentChunkBytes {
			b.Fatalf("status %d, bytes %d", w.status, w.bytes)
		}
	}
}

// Count individual HTTP requests with a fixed number of concurrent readers.
// Include each request's normal admission and per-64 KiB delivery checks.
func BenchmarkAttachmentDownloadConcurrency(b *testing.B) {
	f, path := benchmarkDownloadFixture(b)
	for _, size := range []int{64 << 10, 128 << 10, int(store.AttachmentChunkBytes)} {
		for _, workers := range []int{1, 4, 16} {
			b.Run(fmt.Sprintf("%dKiB/readers=%d", size>>10, workers), func(b *testing.B) {
				b.SetBytes(int64(size))
				b.ReportAllocs()
				var wg sync.WaitGroup
				for worker := range workers {
					wg.Go(func() {
						peer := 1 + worker%2
						for i := worker; i < b.N; i += workers {
							start := (i % (int(store.AttachmentChunkBytes) / size)) * size
							r := httptest.NewRequest(http.MethodGet, path, nil)
							r.Header.Set("Authorization", "Bearer "+f.tokens[peer])
							r.Header.Set("X-Chirp-Entry", f.entries[peer].EntryID)
							want := http.StatusOK
							if size < int(store.AttachmentChunkBytes) {
								r.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", start, start+size-1))
								want = http.StatusPartialContent
							}
							w := &downloadSink{header: make(http.Header)}
							f.handler.ServeHTTP(w, r)
							if w.status != want || w.bytes != size {
								b.Errorf("status %d, bytes %d", w.status, w.bytes)
								return
							}
						}
					})
				}
				wg.Wait()
			})
		}
	}
}
