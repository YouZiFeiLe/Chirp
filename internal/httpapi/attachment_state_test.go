package httpapi

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testadmin"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testclient"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testdb"
)

type attachmentAPIFixture struct {
	db          *store.Store
	files       *AttachmentStorage
	handler     http.Handler
	root        string
	members     []store.Member
	entries     []store.RoomAdmission
	tokens      []string
	disconnects []func()
}

func newAttachmentAPIFixture(t testing.TB) *attachmentAPIFixture {
	t.Helper()
	ctx := context.Background()
	db, err := store.Open(ctx, testdb.Path(t))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	f := &attachmentAPIFixture{db: db, root: t.TempDir()}
	f.files, err = NewAttachmentStorage(db, f.root)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { f.files.Close() })
	for _, name := range []string{"owner", "peer", "late"} {
		m, token, err := testclient.AddMember(ctx, db, name)
		if err != nil {
			t.Fatal(err)
		}
		a, err := db.JoinRoom(ctx, m, store.DefaultRoomID, 1, 0)
		if err != nil {
			t.Fatal(err)
		}
		f.members = append(f.members, m)
		f.entries = append(f.entries, a)
		f.tokens = append(f.tokens, token)
		_, disconnect, err := f.files.connect(ctx, a.Identity())
		if err != nil {
			t.Fatal(err)
		}
		f.disconnects = append(f.disconnects, disconnect)
		t.Cleanup(disconnect)
	}
	f.handler = New(db, &fakeMedia{}, Services{Attachments: f.files}, slog.New(slog.NewTextHandler(io.Discard, nil)))
	return f
}
func (f *attachmentAPIFixture) base(id string) string {
	return "/v1/rooms/" + store.DefaultRoomID + "/attachments/" + id
}
func (f *attachmentAPIFixture) request(t testing.TB, index int, method, path string, body []byte, want int) *httptest.ResponseRecorder {
	t.Helper()
	r := httptest.NewRequest(method, path, bytes.NewReader(body))
	r.Header.Set("Authorization", "Bearer "+f.tokens[index])
	r.Header.Set("X-Chirp-Entry", f.entries[index].EntryID)
	if method == "PUT" {
		r.Header.Set("Content-Type", "application/octet-stream")
	}
	w := httptest.NewRecorder()
	f.handler.ServeHTTP(w, r)
	if w.Code != want {
		t.Fatalf("%s %s: %d want %d %s", method, path, w.Code, want, w.Body.String())
	}
	return w
}
func (f *attachmentAPIFixture) create(t *testing.T, id string, data []byte) {
	f.reserve(t, id, data, 201)
}

func (f *attachmentAPIFixture) reserve(t *testing.T, id string, data []byte, want int) *httptest.ResponseRecorder {
	t.Helper()
	digest := sha256.Sum256(data)
	body, _ := json.Marshal(map[string]any{"id": id, "entry_id": f.entries[0].EntryID, "ciphertext_size": len(data), "ciphertext_sha256": hex.EncodeToString(digest[:]), "recipients": []string{f.entries[0].Identity(), f.entries[1].Identity()}})
	return f.request(t, 0, "POST", strings.TrimSuffix(f.base(""), "/"), body, want)
}

func TestMaintenanceFinishesExistingAttachmentOnly(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id, data := strings.Repeat("a", 32), make([]byte, 64)
	f.create(t, id, data)
	if _, err := f.db.SetMaintenance(t.Context(), testadmin.Session(t, f.db).Value, 0, 10); err != nil {
		t.Fatal(err)
	}
	f.create(t, id, data)
	blocked := f.reserve(t, strings.Repeat("b", 32), data, 503)
	if !strings.Contains(blocked.Body.String(), "MAINTENANCE_ACTIVE") {
		t.Fatal(blocked.Body.String())
	}
	f.request(t, 0, "PUT", f.base(id)+"/chunks/0", data, 204)
	f.request(t, 0, "POST", f.base(id)+"/complete", nil, 200)
	stats, err := f.db.RuntimeStats(t.Context())
	if err != nil || stats.Deliveries != 1 || stats.Uploads != 0 || stats.ReservedBytes != int64(len(data)) {
		t.Fatal(stats, err)
	}
	f.request(t, 1, "GET", f.base(id)+"/chunks/0", nil, 200)
	sum := sha256.Sum256(data)
	f.request(t, 1, "POST", f.base(id)+"/received", []byte(`{"ciphertext_sha256":"`+hex.EncodeToString(sum[:])+`"}`), 200)
	stats, err = f.db.RuntimeStats(t.Context())
	if err != nil || stats.Deliveries != 0 || stats.ReservedBytes != 0 {
		t.Fatal(stats, err)
	}
}

func TestAttachmentCancellationDuringChunkCannotPublishOrResurrect(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("a", 32)
	data := bytes.Repeat([]byte{7}, 32)
	f.create(t, id, data)
	body := &attachmentRevokingReader{data: bytes.NewReader(data), revoke: func() {
		f.request(t, 0, "POST", f.base(id)+"/cancel", nil, 200)
		f.request(t, 0, "POST", f.base(id)+"/cancel", nil, 200)
		f.request(t, 0, "POST", f.base(id)+"/complete", nil, 410)
		f.request(t, 1, "GET", f.base(id)+"/chunks/0", nil, 410)
		f.request(t, 2, "GET", f.base(id)+"/chunks/0", nil, 404)
	}}
	r := httptest.NewRequest("PUT", f.base(id)+"/chunks/0", body)
	r.ContentLength = 32
	r.Header.Set("Authorization", "Bearer "+f.tokens[0])
	r.Header.Set("X-Chirp-Entry", f.entries[0].EntryID)
	r.Header.Set("Content-Type", "application/octet-stream")
	w := httptest.NewRecorder()
	f.handler.ServeHTTP(w, r)
	if w.Code != 410 {
		t.Fatal("cancelled chunk did not stop", w.Code, w.Body.String())
	}
	f.request(t, 0, "PUT", f.base(id)+"/chunks/0", data, 410)
	f.request(t, 0, "POST", f.base(id)+"/complete", nil, 410)
	response := f.request(t, 1, "GET", f.base(id), nil, 200)
	var state attachmentResponse
	if err := json.Unmarshal(response.Body.Bytes(), &state); err != nil || state.State != store.AttachmentCancelled || state.Uploaded != 0 {
		t.Fatal(state, err)
	}
	if _, err := os.Stat(filepath.Join(f.root, id)); !os.IsNotExist(err) {
		t.Fatal("cancel left ciphertext", err)
	}
	f.request(t, 2, "GET", f.base(id), nil, 404)
	f.request(t, 1, "POST", f.base(id)+"/cancel", nil, 404)
}

func TestAttachmentCompleteVerifiesCiphertextAndCancelKeepsCompletedContent(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	for _, digit := range []string{"a", "b"} {
		id := strings.Repeat(digit, 32)
		data := bytes.Repeat([]byte{9}, 32)
		f.create(t, id, data)
		f.request(t, 0, "PUT", f.base(id)+"/chunks/0", data, 204)
		f.request(t, 1, "GET", f.base(id)+"/chunks/0", nil, 409)
		if digit == "a" {
			if err := os.WriteFile(filepath.Join(f.root, id, "ciphertext"), bytes.Repeat([]byte{8}, 32), 0600); err != nil {
				t.Fatal(err)
			}
			response := f.request(t, 0, "POST", f.base(id)+"/complete", nil, 409)
			if !strings.Contains(response.Body.String(), "ATTACHMENT_INTEGRITY") {
				t.Fatal(response.Body.String())
			}
			f.request(t, 0, "POST", f.base(id)+"/cancel", nil, 200)
		} else {
			f.request(t, 0, "POST", f.base(id)+"/complete", nil, 200)
			response := f.request(t, 0, "POST", f.base(id)+"/cancel", nil, 200)
			var state attachmentResponse
			if err := json.Unmarshal(response.Body.Bytes(), &state); err != nil || state.State != store.AttachmentCompleted {
				t.Fatal(state, err)
			}
			f.request(t, 1, "GET", f.base(id)+"/chunks/0", nil, 200)
		}
	}
}

func TestVerifyReadsExactCiphertextAcrossChunkBoundaries(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("e", 32)
	data := bytes.Repeat([]byte{0xa5}, int(2*store.AttachmentChunkBytes)+17)
	sum := sha256.Sum256(data)
	a := store.Attachment{ID: id, Size: int64(len(data)), Digest: hex.EncodeToString(sum[:])}
	if err := os.Mkdir(filepath.Join(f.root, id), 0700); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(f.root, id, "ciphertext")
	for _, tc := range []struct {
		name string
		body []byte
		ok   bool
	}{
		{"whole", data, true},
		{"short", data[:len(data)-1], false},
		{"long", append(bytes.Clone(data), 0), false},
		{"wrong tail", append(bytes.Clone(data[:len(data)-1]), 0), false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if err := os.WriteFile(path, tc.body, 0600); err != nil {
				t.Fatal(err)
			}
			err := f.files.verify(t.Context(), a)
			if tc.ok && err != nil || !tc.ok && !errors.Is(err, store.ErrAttachmentConflict) {
				t.Fatal("verification result", err)
			}
		})
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if err := f.files.verify(ctx, a); !errors.Is(err, context.Canceled) {
		t.Fatal("cancelled verification continued", err)
	}
}

func TestAttachmentEventsNotifyOriginalRecipientAndCloseOnReentry(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	server := httptest.NewServer(f.handler)
	defer server.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	request, _ := http.NewRequestWithContext(ctx, "GET", server.URL+f.base("events"), nil)
	request.Header.Set("Authorization", "Bearer "+f.tokens[1])
	request.Header.Set("X-Chirp-Entry", f.entries[1].EntryID)
	response, err := server.Client().Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	scanner := bufio.NewScanner(response.Body)
	readHint := func() uint64 {
		t.Helper()
		for scanner.Scan() {
			if strings.HasPrefix(scanner.Text(), "data: ") {
				var hint struct {
					Revision uint64 `json:"revision"`
					ServerID string `json:"server_id"`
				}
				if err := json.Unmarshal([]byte(strings.TrimPrefix(scanner.Text(), "data: ")), &hint); err != nil || hint.Revision == 0 || hint.ServerID == "" {
					t.Fatal(hint, err)
				}
				return hint.Revision
			}
		}
		t.Fatal("missing event", scanner.Err())
		return 0
	}
	first := readHint()
	id := strings.Repeat("d", 32)
	f.create(t, id, make([]byte, 32))
	next := readHint()
	if next <= first {
		t.Fatal("creation did not advance room revision")
	}
	f.request(t, 0, "POST", f.base(id)+"/cancel", nil, 200)
	if readHint() <= next {
		t.Fatal("cancellation did not advance revision")
	}
	body := f.request(t, 1, "GET", strings.TrimSuffix(f.base(""), "/"), nil, 200).Body.Bytes()
	if !bytes.Contains(body, []byte(`"state":"cancelled"`)) || bytes.Contains(body, []byte("owner_identity")) {
		t.Fatal(string(body))
	}
	body = f.request(t, 2, "GET", strings.TrimSuffix(f.base(""), "/"), nil, 200).Body.Bytes()
	if bytes.Contains(body, []byte(id)) {
		t.Fatal("catalog exposed another audience's object")
	}
	if err = f.db.LeaveRoom(ctx, f.members[1], store.DefaultRoomID, f.entries[1].EntryID); err != nil {
		t.Fatal(err)
	}
	revoked := false
	for scanner.Scan() {
		if scanner.Text() == "event: revoked" {
			revoked = true
			break
		}
	}
	if !revoked {
		t.Fatal("stream survived admission revocation", scanner.Err())
	}
	cancel()
	fresh, err := f.db.JoinRoom(context.Background(), f.members[1], store.DefaultRoomID, 2, 0)
	if err != nil {
		t.Fatal(err)
	}
	f.entries[1] = fresh
	f.request(t, 1, "GET", f.base(id), nil, 404)
}

func TestAttachmentChunkProgressCoalescesCatalogNotifications(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("e", 32)
	data := bytes.Repeat([]byte{0xab}, int(store.AttachmentChunkBytes*4+16))
	f.create(t, id, data)
	reserved, _ := f.files.feed.snapshot(store.DefaultRoomID)
	for index := range 5 {
		start := int64(index) * store.AttachmentChunkBytes
		end := min(start+store.AttachmentChunkBytes, int64(len(data)))
		f.request(t, 0, "PUT", f.base(id)+"/chunks/"+string('0'+rune(index)), data[start:end], 204)
		revision, _ := f.files.feed.snapshot(store.DefaultRoomID)
		if revision != reserved+1 {
			t.Fatal("bulk progress flooded the full-catalog feed", index, revision, reserved)
		}
	}
	f.request(t, 0, "POST", f.base(id)+"/complete", nil, 200)
	completed, _ := f.files.feed.snapshot(store.DefaultRoomID)
	if completed != reserved+2 {
		t.Fatal("completion did not notify receivers", completed, reserved)
	}
	if err := f.files.reap(t.Context(), slog.Default()); err != nil {
		t.Fatal(err)
	}
	afterGC, _ := f.files.feed.snapshot(store.DefaultRoomID)
	if afterGC != completed {
		t.Fatal("idle GC emitted a spurious change", afterGC, completed)
	}
}

func TestInvalidAttachmentCatalogRequestsDoNotRetainRoomFeeds(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	for index := range 100 {
		path := "/v1/rooms/missing-" + strconv.Itoa(index) + "/attachments"
		f.request(t, 0, "GET", path, nil, 404)
	}
	f.files.feed.mu.Lock()
	defer f.files.feed.mu.Unlock()
	if len(f.files.feed.rooms) != 0 {
		t.Fatalf("rejected catalog requests retained %d room feeds", len(f.files.feed.rooms))
	}
}

func TestAttachmentFeedReleasesLastWatcherAndPreservesRevisions(t *testing.T) {
	feed := newAttachmentFeed()
	first := feed.watchRoom("room-a")
	second := feed.watchRoom("room-a")
	before, changed := feed.snapshot("room-a")
	unwatched := feed.currentRevision("room-b")
	for i := range 1000 {
		feed.notify("unused-" + strconv.Itoa(i))
	}
	if feed.currentRevision("room-b") != unwatched || len(feed.rooms) != 1001 {
		t.Fatal("another room's activity affected an unobserved catalog")
	}
	feed.pruneRooms(feed.started.Add(time.Minute))
	if len(feed.rooms) != 1 || feed.currentRevision("room-a") != before {
		t.Fatal("sweep changed a watched room or retained idle rooms")
	}
	first()
	feed.pruneRooms(feed.started.Add(2 * time.Minute))
	feed.notify("room-a")
	select {
	case <-changed:
	default:
		t.Fatal("remaining watcher missed its notification")
	}
	last := feed.currentRevision("room-a")
	second()
	feed.pruneRooms(feed.started.Add(3 * time.Minute))
	if len(feed.rooms) != 0 || feed.currentRevision("room-a") < last {
		t.Fatal("last watcher retained the room or reset its revision")
	}
	feed.notify("room-a")
	reconnected := feed.watchRoom("room-a")
	defer reconnected()
	next, wake := feed.snapshot("room-a")
	if next <= last || wake == nil {
		t.Fatal("reconnect lost the change made without a subscriber")
	}
	unwatched = feed.currentRevision("room-b")
	feed.notifyRooms([]string{"room-a", "room-a"})
	if feed.currentRevision("room-b") != unwatched || feed.currentRevision("room-a") != next+1 {
		t.Fatal("cleanup should notify each affected room exactly once")
	}
	select {
	case <-wake:
	default:
		t.Fatal("cleanup missed the recreated feed")
	}
}

func TestAttachmentRevisionAheadOfSweepIsRetained(t *testing.T) {
	feed := newAttachmentFeed()
	for range 5 {
		feed.notify("busy")
	}
	last := feed.currentRevision("busy")
	feed.pruneRooms(feed.started.Add(time.Microsecond))
	if feed.rooms["busy"] == nil || feed.currentRevision("busy") != last {
		t.Fatal("sweep reset a newer room revision")
	}
	feed.pruneRooms(feed.started.Add(time.Minute))
	if feed.rooms["busy"] != nil || feed.currentRevision("busy") <= last {
		t.Fatal("later sweep did not safely forget the room")
	}
}

func TestSlowAttachmentUploadCanReturnReceiptAfterOrdinaryWriteTimeout(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("f", 32)
	data := bytes.Repeat([]byte{0x42}, 32)
	f.create(t, id, data)
	server := httptest.NewUnstartedServer(f.handler)
	server.Config.ReadTimeout = 100 * time.Millisecond
	server.Config.WriteTimeout = 100 * time.Millisecond
	server.Start()
	defer server.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	// The second request retries the same bytes after a lost receipt. Both
	// paths must support a progressing body beyond the ordinary HTTP timeout.
	for _, operation := range []string{"upload", "retry"} {
		t.Run(operation, func(t *testing.T) {
			reader, writer := io.Pipe()
			defer reader.Close()
			written := make(chan error, 1)
			go func() {
				_, err := writer.Write(data[:16])
				if err == nil {
					time.Sleep(250 * time.Millisecond)
					_, err = writer.Write(data[16:])
				}
				writer.CloseWithError(err)
				written <- err
			}()
			r, err := http.NewRequestWithContext(ctx, "PUT", server.URL+f.base(id)+"/chunks/0", reader)
			if err != nil {
				t.Fatal(err)
			}
			r.ContentLength = int64(len(data))
			r.Header.Set("Authorization", "Bearer "+f.tokens[0])
			r.Header.Set("X-Chirp-Entry", f.entries[0].EntryID)
			r.Header.Set("Content-Type", "application/octet-stream")
			response, err := server.Client().Do(r)
			if err != nil {
				t.Fatal("progressing body lost its receipt to the ordinary HTTP timeout", err)
			}
			defer response.Body.Close()
			if response.StatusCode != http.StatusNoContent {
				body, _ := io.ReadAll(response.Body)
				t.Fatalf("receipt: %d %s", response.StatusCode, body)
			}
			if err := <-written; err != nil {
				t.Fatal(err)
			}
			a, err := f.db.Attachment(ctx, f.members[0], store.DefaultRoomID, f.entries[0].EntryID, id)
			if err != nil || a.Uploaded != 1 {
				t.Fatal("receipt did not match durable progress", a, err)
			}
		})
	}
}

func TestAttachmentStreamClosesAtAdmissionExpiryWithoutAWrite(t *testing.T) {
	t.Parallel()
	f := newAttachmentAPIFixture(t)
	raw, err := sql.Open("sqlite", f.db.Path())
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	if _, err = raw.Exec("UPDATE room_admissions SET expires_at=unixepoch()+2 WHERE member_id=?", f.members[1].ID); err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(f.handler)
	defer server.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, "GET", server.URL+f.base("events"), nil)
	req.Header.Set("Authorization", "Bearer "+f.tokens[1])
	req.Header.Set("X-Chirp-Entry", f.entries[1].EntryID)
	response, err := server.Client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	reader := bufio.NewReader(response.Body)
	if name, _ := readStateEvent(t, reader); name != "state" {
		t.Fatal(name)
	}
	if name, _ := readStateEvent(t, reader); name != "revoked" {
		t.Fatal(name)
	}
}
