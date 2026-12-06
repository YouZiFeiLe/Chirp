package main

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ed25519"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func attachmentFixture(t *testing.T) *attachmentSession {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	s := &attachmentSession{ctx: ctx, cancel: cancel, entry: "member_xyz.login_1.entry_a", room: "room_one", revision: "first",
		cache: t.TempDir(), media: &mediaSession{group: "initial", until: ticks() + 120000}, files: map[string]*transfer{}, notify: func(string, any) {},
		catalogWake: make(chan struct{}, 1), scheduleWake: make(chan struct{}, 1)}
	t.Cleanup(func() { cancel(); s.workers.Wait() })
	return s
}
func fixtureFile(s *attachmentSession, id int, size int64) *transfer {
	i := fileInfo{Version: 1, Room: s.room, Sender: s.entry, Name: "sample.jpg", MIME: "image/jpeg", ID: fmt.Sprintf("%032x", id), Size: size, Digest: strings.Repeat("0", 64)}
	return &transfer{session: s, entry: s.entry, base: s.base, credential: s.credential, media: s.media, d: descriptor{Info: i, Key: bytes.Repeat([]byte{3}, 32)}, group: "initial", cache: filepath.Join(s.cache, i.ID+".cipher")}
}
func fixtureRemote(v *transfer, state string, revision uint64) remoteFile {
	i := v.d.Info
	r := remoteFile{ID: i.ID, Room: i.Room, Size: i.cipherSize(), Digest: i.Digest, State: state, Revision: revision, Updated: time.Now().Unix(), Expires: time.Now().Add(time.Hour).Unix(), Protocol: 3, Chunk: fileChunk}
	if r.uploaded() {
		r.Uploaded = int((r.Size + fileChunk - 1) / fileChunk)
		r.Completed = r.Updated
	}
	return r
}

func TestAttachmentSelectionErrors(t *testing.T) {
	s := attachmentFixture(t)
	e := engine{session: &session{}, room: &activeRoom{join: admission{Room: s.room, Identity: s.entry}, media: s.media}}
	e.fileScope.Store(s)
	selectFile := func(path string) error {
		_, err := e.handle(t.Context(), command{Op: "upload", Args: args{
			Path: path, Entry: s.entry, Revision: s.revision, Group: groupID(e.room.snap),
		}})
		return err
	}
	dir := t.TempDir()
	for _, tc := range []struct {
		name string
		size int64
		want string
	}{
		// At the file limit selection proceeds to the room's recipient check.
		{"limit.mp4", 100 << 20, "ATTACHMENT_NO_RECIPIENTS"},
		{"over.mp4", (100 << 20) + 1, "ATTACHMENT_TOO_LARGE"},
		// At the preview limit the engine proceeds to validate the thumbnail.
		{"limit.jpg", 20 << 20, "ATTACHMENT_INVALID"},
		{"file-only.jpg", (20 << 20) + 1, "ATTACHMENT_NO_RECIPIENTS"},
		{"over.jpg", (100 << 20) + 1, "ATTACHMENT_TOO_LARGE"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			path := filepath.Join(dir, tc.name)
			f, err := os.Create(path)
			ok(t, err)
			ok(t, f.Truncate(tc.size))
			ok(t, f.Close())
			if err = selectFile(path); err == nil || err.Error() != tc.want || safeLogError(err) != tc.want {
				t.Fatalf("selection returned %v, want %s", err, tc.want)
			}
		})
	}
	for _, path := range []string{dir, filepath.Join(dir, "missing.mp4")} {
		if err := selectFile(path); !errors.Is(err, errAttachmentSourceUnavailable) || safeLogError(err) != err.Error() {
			t.Fatalf("unreadable selection returned %v", err)
		}
	}
	s.media.until = 0
	if err := selectFile(filepath.Join(dir, "limit.mp4")); !errors.Is(err, errContentPaused) {
		t.Fatalf("expired media lease returned %v", err)
	}
}

func TestAttachmentLargeFilesBetweenWindowsClients(t *testing.T) {
	if *startupProtocol == "" {
		t.Skip("requires two Windows protocol processes")
	}
	_, signer, err := ed25519.GenerateKey(nil)
	ok(t, err)
	var link attachmentTestDownlink
	f := serviceWithHTTP(t, startSFU(t), signer, link.wrap)
	sender := startProtocol(t, f, enrollStartupDevice(t, f, "Sender"))
	receiver := startProtocol(t, f, enrollStartupDevice(t, f, "Receiver"))
	type joinedRoom struct{ Identity, CacheRevision string }
	var host, guest joinedRoom
	ok(t, json.Unmarshal(sender.join(t).Data, &host))
	sender.room(t, time.Time{}, "first member ready", func(s startupState) bool { return s.Ready && len(s.Peers) == 1 })
	joining := time.Now()
	ok(t, json.Unmarshal(receiver.join(t).Data, &guest))
	verifyStartupPeers(t, joining, receiver, sender, guest.Identity, host.Identity)
	_, group := waitForStartupGroup(t, joining, []*startupClient{sender, receiver}, guest.Identity)

	checkTransfer := func(t *testing.T, name string, size int64, inCall bool) {
		dir := t.TempDir()
		source := filepath.Join(dir, name)
		file, err := os.Create(source)
		ok(t, err)
		defer file.Close()
		want := sha256.New()
		writer := io.MultiWriter(file, want)
		block := random(fileChunk)
		for written := int64(0); written < size; written += fileChunk {
			block[0] = byte(written / fileChunk)
			_, err = writer.Write(block[:min(int64(fileChunk), size-written)])
			ok(t, err)
		}
		ok(t, file.Close())
		start := time.Now()
		var selected struct{ ID string }
		ok(t, json.Unmarshal(sender.call(t, "upload", args{Path: source, Group: group, Entry: host.Identity, Revision: host.CacheRevision}).Data, &selected))
		if selected.ID == "" {
			t.Fatal("file selection returned no attachment ID")
		}
		waitDone := func(client *startupClient, since time.Time, operation string) {
			t.Helper()
			var started uint64
			client.wait(t, since, operation, func(frame startupFrame) bool {
				if frame.Event != "transfer" {
					return false
				}
				var state struct {
					ID, Error, Operation string
					Done, Running        bool
					Number               uint64
				}
				ok(t, json.Unmarshal(frame.Data, &state))
				if state.ID != selected.ID {
					return false
				}
				if state.Error != "" {
					t.Fatalf("%s: %s", operation, state.Error)
				}
				if state.Running && state.Operation == operation {
					started = state.Number
				}
				return started != 0 && state.Number > started && state.Done && !state.Running
			})
		}
		waitDone(sender, start, "upload")
		receiver.wait(t, start, "attachment announcement", func(frame startupFrame) bool {
			if frame.Event != "chat" {
				return false
			}
			var message struct{ File *fileInfo }
			ok(t, json.Unmarshal(frame.Data, &message))
			i := message.File
			if i == nil || i.ID != selected.ID {
				return false
			}
			if i.Name != name || i.Size != size || i.Thumbnail || i.isImage() || (filepath.Ext(name) == ".jpg" && i.MIME != "application/octet-stream") {
				t.Fatalf("wrong file metadata: name=%q size=%d mime=%q thumbnail=%v", i.Name, i.Size, i.MIME, i.Thumbnail)
			}
			return true
		})
		waitDownload := func() { waitDone(receiver, start, "download") }
		if inCall {
			withAttachmentTestVoice(t, sender, receiver, group, waitDownload)
		} else {
			waitDownload()
		}
		sender.wait(t, start, "sender delivery receipt", func(frame startupFrame) bool {
			if frame.Event != "deliveries" {
				return false
			}
			var v struct {
				Entry, Revision string
				Reports         map[string]*deliveryReport
			}
			ok(t, json.Unmarshal(frame.Data, &v))
			r := v.Reports[selected.ID]
			return v.Entry == host.Identity && v.Revision == host.CacheRevision && r != nil &&
				r.State == "delivered" && r.Pending == 0 && r.Received == 1 && r.Skipped == 0 && r.Copy == ""
		})
		var detail struct{ Report deliveryReport }
		ok(t, json.Unmarshal(sender.call(t, "deliveryDetail", args{ID: selected.ID, Entry: host.Identity, Revision: host.CacheRevision}).Data, &detail))
		if detail.Report.State != "delivered" || detail.Report.Copy == "" {
			t.Fatal("missing terminal staging observation")
		}
		dest := filepath.Join(dir, "received-"+name)
		export := args{ID: selected.ID, Entry: guest.Identity, Revision: guest.CacheRevision, Path: dest}
		receiver.call(t, "prepareExport", export)
		saving := time.Now()
		receiver.call(t, "download", export)
		waitDone(receiver, saving, "export")
		copyFile, err := os.Open(dest)
		ok(t, err)
		defer copyFile.Close()
		got := sha256.New()
		n, err := io.Copy(got, copyFile)
		ok(t, err)
		if n != size || !bytes.Equal(got.Sum(nil), want.Sum(nil)) {
			t.Fatalf("exported file mismatch: %d bytes, SHA-256 %x", n, got.Sum(nil))
		}
		if inCall {
			sent, err := os.ReadFile(source)
			ok(t, err)
			received, err := os.ReadFile(dest)
			ok(t, err)
			if !bytes.Equal(received, sent) {
				t.Fatal("weak-link export differs from source")
			}
		}
		t.Logf("verified %d bytes and matching SHA-256 in %s", n, time.Since(start).Round(time.Millisecond))
	}
	t.Run("100 MiB video", func(t *testing.T) { checkTransfer(t, "video.mp4", 100<<20, false) })
	t.Run("image above preview limit", func(t *testing.T) { checkTransfer(t, "photo.jpg", 25<<20, false) })
	t.Run("in-call slow receiver", func(t *testing.T) {
		firstVoice(t, sender, receiver, host.Identity, guest.Identity, group)
		firstVoice(t, receiver, sender, guest.Identity, host.Identity, group)
		link.enabled.Store(true)
		defer link.enabled.Store(false)
		checkTransfer(t, "voice-call.bin", 4<<20+17, true)
		// Drain both protocol streams up to a response after the export.
		sender.call(t, "room", args{})
		receiver.call(t, "room", args{})
		link.check(t, sender, receiver, group)
	})
}

// Read a real outgoing descriptor independently of the Windows thumbnail
// functions. CryptoKit's combined box is nonce || ciphertext || tag.
func openReferenceThumbnail(t *testing.T, d descriptor) []byte {
	t.Helper()
	extract := hmac.New(sha256.New, []byte(d.Info.ID))
	extract.Write(d.Key)
	expand := hmac.New(sha256.New, extract.Sum(nil))
	expand.Write([]byte("Chirp attachment thumbnail v1"))
	expand.Write([]byte{1})
	block, err := aes.NewCipher(expand.Sum(nil))
	ok(t, err)
	gcm, err := cipher.NewGCM(block)
	ok(t, err)
	records := max(int64(1), (d.Info.Size+262143)/262144)
	aad := fmt.Sprintf("Chirp attachment AES256GCM v1\n%s\n%s\n%s\n%d\n%d\n-1\n", d.Info.Room, d.Info.Sender, d.Info.ID, d.Info.Size, records)
	if len(d.Thumbnail) < 28 {
		t.Fatal("short combined box")
	}
	plain, err := gcm.Open(nil, d.Thumbnail[:12], d.Thumbnail[12:], []byte(aad))
	ok(t, err)
	return plain
}

func TestAttachmentMacThumbnailVector(t *testing.T) {
	// Generated independently with OpenSSL via Node HKDF/AES-GCM. The literal
	// associated data matches AttachmentCrypto.aad(info,index:-1) byte for byte.
	d := descriptor{Info: fileInfo{ID: "0123456789abcdef0123456789abcdef", Room: "room_one", Sender: "member_xyz.login_1.entry_a", Size: 17}, Key: make([]byte, 32)}
	for i := range d.Key {
		d.Key[i] = byte(i)
	}
	vector, err := hex.DecodeString("000102030405060708090a0bb50b50af8565e8b9f46d2fa79e35068e7d2344bc49b742bcf71ee65574ff6100")
	ok(t, err)
	plain, err := d.thumbnail(vector, true)
	ok(t, err)
	if string(plain) != "thumbnail-vector" {
		t.Fatal("different Mac-format plaintext")
	}
	sealed, err := d.thumbnail(plain, false)
	ok(t, err)
	if len(sealed) != len(plain)+28 || bytes.Equal(sealed, vector) {
		t.Fatal("nonce or combined format")
	}
	d.Info.Size++
	if _, err = d.thumbnail(vector, true); err == nil {
		t.Fatal("accepted a thumbnail bound to another object")
	}
	if _, err = d.thumbnail(make([]byte, 6144-27), false); err == nil {
		t.Fatal("ignored encrypted thumbnail limit")
	}
}

func TestAttachmentLocalPreviewExportAndScope(t *testing.T) {
	s := attachmentFixture(t)
	payload := []byte("authenticated original bytes")
	v := fixtureFile(s, 1, int64(len(payload)))
	v.source = filepath.Join(t.TempDir(), "original")
	ok(t, os.WriteFile(v.source, payload, 0600))
	ok(t, s.register(v))
	ok(t, v.prepare(t.Context()))
	// Roster replacement or an expired media lease cannot erase ownership of a
	// verified local copy. The sender's own image must remain exportable.
	s.media.group = "replacement"
	s.media.until = 0
	a := args{ID: v.d.Info.ID, Entry: s.entry, Revision: s.revision, Path: filepath.Join(t.TempDir(), "saved.jpg")}
	for _, wrong := range []args{{ID: a.ID, Entry: "another", Revision: a.Revision}, {ID: a.ID, Entry: a.Entry, Revision: "cleared"}} {
		if _, err := s.command(t.Context(), "previewFile", wrong); err == nil {
			t.Fatal("stale preview")
		}
	}
	preview, err := s.command(t.Context(), "previewFile", a)
	ok(t, err)
	if !bytes.Equal(preview.(obj)["file"].([]byte), payload) {
		t.Fatal("preview changed original")
	}
	ok(t, v.download(t.Context(), a.Path))
	got, err := os.ReadFile(a.Path)
	ok(t, err)
	if !bytes.Equal(got, payload) {
		t.Fatal("exported content changed")
	}
	if err = v.download(t.Context(), a.Path); err == nil {
		t.Fatal("overwrote previous export")
	}
	s.mu.Lock()
	s.downloads = 2
	s.mu.Unlock()
	second := a
	second.Path = filepath.Join(t.TempDir(), "local.jpg")
	_, err = s.command(t.Context(), "download", second)
	ok(t, err)
	s.mu.Lock()
	done := v.jobDone
	s.mu.Unlock()
	<-done
	copy, err := os.ReadFile(second.Path)
	ok(t, err)
	if !bytes.Equal(copy, payload) || s.downloads != 2 {
		t.Fatal("exporting a local copy used a network download slot")
	}
	before, err := os.ReadDir(s.cache)
	ok(t, err)
	if len(before) != 1 || !strings.HasSuffix(before[0].Name(), ".cipher") {
		t.Fatal("plaintext in app cache")
	}
	e := engine{room: &activeRoom{}, session: &session{}}
	e.fileScope.Store(s)
	for _, wrong := range []args{{Entry: "earlier", Revision: s.revision}, {Entry: s.entry, Revision: "retired"}, {Entry: s.entry, Revision: s.revision, Group: "wrong"}} {
		if _, err = e.handle(t.Context(), command{Op: "upload", Args: wrong}); err == nil || err.Error() != "ATTACHMENT_UNAVAILABLE" {
			t.Fatalf("picker scope %v", err)
		}
	}
	v.d.Info.Size++
	if _, err = v.preview(t.Context()); err == nil {
		t.Fatal("corrupt body returned for preview")
	}
	v.d.Info.Size--
}

func TestPrepareExportRestoresMissingCacheAndKeepsIncomingActionsLocal(t *testing.T) {
	s := attachmentFixture(t)
	body := []byte("previously authenticated attachment")
	transfer := fixtureFile(s, 403, int64(len(body)))
	var sealed bytes.Buffer
	ok(t, transfer.d.transform(t.Context(), bytes.NewReader(body), &sealed, true, func() error { return nil }))
	hash := fmt.Sprintf("%x", sha256.Sum256(sealed.Bytes()))
	transfer.d.Info.Digest = hash
	var reads atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.Contains(r.URL.Path, "/chunks/") {
			reads.Add(1)
			w.Header().Set("Content-Type", "application/octet-stream")
			http.ServeContent(w, r, "chunk", time.Time{}, bytes.NewReader(sealed.Bytes()))
			return
		}
		remote := fixtureRemote(transfer, "completed", 2)
		remote.Hashes = []string{hash}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(remote)
	}))
	defer server.Close()
	transfer.base = server.URL
	transfer.cached = true
	ok(t, s.register(transfer))
	a := args{ID: transfer.d.Info.ID, Entry: s.entry, Revision: s.revision}
	if _, err := s.command(t.Context(), "cancelFile", a); err == nil {
		t.Fatal("incoming file exposed sender cancellation")
	}
	if _, err := s.command(t.Context(), "pauseFile", a); err == nil {
		t.Fatal("idle download exposed pause")
	}
	e := engine{session: &session{}}
	e.fileScope.Store(s)
	for i := 0; i < 2; i++ {
		res, err := e.handle(t.Context(), command{Op: "prepareExport", Args: a})
		ok(t, err)
		if res.(obj)["revision"] != s.revision || res.(obj)["name"] != transfer.d.Info.Name {
			t.Fatal("folder picker preparation lost its admission")
		}
	}
	if reads.Load() != 1 {
		t.Fatal("missing cache was not restored exactly once", reads.Load())
	}
	got, err := os.ReadFile(transfer.cache)
	ok(t, err)
	if !bytes.Equal(got, sealed.Bytes()) {
		t.Fatal("export picker opened without authenticated ciphertext")
	}
	bad := a
	bad.Revision = "old"
	if _, err = e.handle(t.Context(), command{Op: "prepareExport", Args: bad}); err == nil {
		t.Fatal("stale picker authorized")
	}
	s.apply(fixtureRemote(transfer, "delivered", 3))
	ok(t, os.Remove(transfer.cache))
	if _, err = e.handle(t.Context(), command{Op: "prepareExport", Args: a}); err == nil || err.Error() != "ATTACHMENT_EXPIRED" || reads.Load() != 1 {
		t.Fatal("requested a discarded remote copy", err)
	}
}

func TestAttachmentExportWindowsNames(t *testing.T) {
	v := fixtureFile(attachmentFixture(t), 404, 4)
	for _, name := range []string{"line\u0085break", "line\u2028break", "line\u2029break", "two\nlines"} {
		v.d.Info.Name = name
		if v.d.valid(v.d.Info.Room, v.d.Info.Sender) {
			t.Fatalf("accepted a name containing a line break: %q", name)
		}
	}
	v.d.Info.Name = "photo:\u0081.jpeg"
	if !v.d.valid(v.d.Info.Room, v.d.Info.Sender) {
		t.Fatal("rejected a macOS-permitted attachment name")
	}
	for name, want := range map[string]string{"风景.jpeg": "风景.jpeg", "a:b?.gif ": "a_b_.gif", "CON": "_CON", " ...": "attachment", "lpt³": "_lpt³"} {
		if got := exportFilename(name); got != want || !filepath.IsLocal(got) {
			t.Fatalf("export name %q produced %q, want %q", name, got, want)
		}
	}
	for _, name := range []string{"CoN.txt", "AUX." + strings.Repeat("a", 251)} {
		got := exportFilename(name)
		if !filepath.IsLocal(got) || len(got) > 255 || filepath.IsLocal(name) && got != name {
			t.Fatalf("invalid device filename transformation %q => %q", name, got)
		}
	}
}

func TestAttachmentReservationsAndScheduler(t *testing.T) {
	s := attachmentFixture(t)
	// Ciphertext overhead, including that of empty files, counts from admission.
	for i := 0; i < 5; i++ {
		v := fixtureFile(s, i, 100<<20)
		ok(t, s.register(v))
	}
	if err := s.register(fixtureFile(s, 5, 12<<20)); err == nil {
		t.Fatal("overcommitted cache")
	}
	v := s.file(fmt.Sprintf("%032x", 0))
	s.discard(v)
	ok(t, s.register(fixtureFile(s, 6, 12<<20)))
	for i := 0; i < 16; i++ {
		v := fixtureFile(s, 20+i, 0)
		v.source = "source"
		ok(t, s.register(v))
	}
	spare := fixtureFile(s, 40, 0)
	spare.source = "source"
	if err := s.register(spare); err == nil {
		t.Fatal("too many outstanding uploads")
	}
	v = s.file(fmt.Sprintf("%032x", 20))
	s.mu.Lock()
	s.uploading = true
	s.mu.Unlock()
	if err := s.start(v, "", false); err == nil {
		t.Fatal("second upload allowed")
	}
	incoming := s.file(fmt.Sprintf("%032x", 1))
	s.mu.Lock()
	s.downloads = 2
	s.mu.Unlock()
	if err := s.start(incoming, "", false); err == nil {
		t.Fatal("third download allowed")
	}
	s.mu.Lock()
	s.downloads = 1
	s.automatic = true
	s.enqueueLocked(incoming)
	s.enqueueLocked(incoming)
	queued := len(s.queue)
	s.mu.Unlock()
	if err := s.start(incoming, "", true); err == nil || queued != 1 {
		t.Fatal("auto-download duplicated")
	}
}

func TestAttachmentSerialAutoAndParallelManualDownload(t *testing.T) {
	s := attachmentFixture(t)
	started := make(chan string, 4)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		started <- strings.TrimPrefix(r.URL.Path, "/")
		<-r.Context().Done()
	}))
	defer func() { s.cancel(); s.workers.Wait(); server.Close() }()
	s.base = server.URL
	var items []*transfer
	for n := 1; n <= 3; n++ {
		v := fixtureFile(s, n, 4)
		ok(t, s.register(v))
		items = append(items, v)
	}
	s.workers.Go(s.downloadLoop)
	for _, v := range items {
		s.apply(fixtureRemote(v, "completed", 2))
	}
	expectStart := func(id string) {
		t.Helper()
		select {
		case value := <-started:
			if value != id {
				t.Fatalf("unexpected active download %s", value)
			}
		case <-time.After(time.Second):
			t.Fatal("missing active download", id)
		}
	}
	expectStart(items[0].d.Info.ID)
	ok(t, s.start(items[2], "", false))
	expectStart(items[2].d.Info.ID)
	if err := s.start(items[1], "", false); !errors.Is(err, errTransferBusy) {
		t.Fatal("third simultaneous download allowed", err)
	}
	s.mu.Lock()
	if !s.automatic || s.downloads != 2 || items[1].running {
		s.mu.Unlock()
		t.Fatal("automatic download bypassed queue")
	}
	s.mu.Unlock()
}

func TestAttachmentTerminalCatalogAndUncertainCancel(t *testing.T) {
	s := attachmentFixture(t)
	var succeed atomic.Bool
	var v *transfer
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" || !strings.HasSuffix(r.URL.Path, "/cancel") || r.Header.Get("X-Chirp-Entry") != "entry_a" {
			http.Error(w, "wrong entry", 400)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		if !succeed.Load() {
			w.WriteHeader(409)
			return
		}
		_ = json.NewEncoder(w).Encode(fixtureRemote(v, "cancelled", 5))
	}))
	defer server.Close()
	s.base = server.URL
	v = fixtureFile(s, 51, 0)
	v.source = "source"
	v.reservationAttempted = true
	ok(t, s.register(v))
	a := args{Entry: s.entry, Revision: s.revision, ID: v.d.Info.ID}
	if _, err := s.command(t.Context(), "cancelFile", a); err == nil {
		t.Fatal("lost cancel reported success")
	}
	if _, err := s.command(t.Context(), "resumeFile", a); err == nil {
		t.Fatal("pending cancel allowed upload")
	}
	succeed.Store(true)
	_, err := s.command(t.Context(), "cancelFile", a)
	ok(t, err)
	s.workers.Wait()
	if s.file(a.ID) != nil {
		t.Fatal("cancelled descriptor retained")
	}
	v = fixtureFile(s, 52, 2)
	v.cached = true
	ok(t, s.register(v))
	s.apply(fixtureRemote(v, "completed", 4))
	s.apply(fixtureRemote(v, "uploading", 3))
	s.apply(fixtureRemote(v, "reserved", 5))
	if v.remoteState != "completed" || v.remoteRevision != 4 {
		t.Fatal("rolled back completed catalog")
	}
	s.apply(fixtureRemote(v, "delivered", 5))
	s.apply(fixtureRemote(v, "completed", 6))
	if !v.cached || v.remoteState != "delivered" {
		t.Fatal("delivery removed verified local copy")
	}
}

func TestAttachmentCleanupAndReceipt(t *testing.T) {
	s := attachmentFixture(t)
	var calls, bodyReads, cancels atomic.Int32
	var incoming *transfer
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if r.Header.Get("X-Chirp-Entry") != "entry_a" {
			w.WriteHeader(400)
			return
		}
		switch {
		case strings.HasSuffix(r.URL.Path, "/received"):
			if calls.Add(1) <= 4 {
				w.WriteHeader(503)
				return
			}
			_ = json.NewEncoder(w).Encode(fixtureRemote(incoming, "delivered", 8))
		case strings.HasSuffix(r.URL.Path, "/cancel"):
			cancels.Add(1)
			w.WriteHeader(204)
		default:
			bodyReads.Add(1)
			w.WriteHeader(500)
		}
	}))
	defer server.Close()
	s.base = server.URL
	incoming = fixtureFile(s, 61, 1)
	incoming.cached = true
	ok(t, s.register(incoming))
	incoming.receipt()
	s.mu.Lock()
	done := incoming.receiptDone
	s.mu.Unlock()
	select {
	case <-done:
	case <-time.After(9 * time.Second):
		t.Fatal("receipt scheduler did not retry")
	}
	if !incoming.acknowledged || calls.Load() != 5 || bodyReads.Load() != 0 {
		t.Fatal("receipt caused redownload or was lost")
	}
	outgoing := fixtureFile(s, 62, 0)
	outgoing.source = "source"
	outgoing.reservationAttempted = true
	ok(t, s.register(outgoing))
	ok(t, os.WriteFile(outgoing.cache, []byte("sealed"), 0600))
	e := engine{}
	e.fileScope.Store(s)
	ok(t, e.closeFiles())
	if cancels.Load() != 1 || !bytes.Equal(outgoing.d.Key, make([]byte, 32)) || incoming.ctx.Err() == nil {
		t.Fatal("cleanup missed reservation or key")
	}
	if _, err := os.Stat(outgoing.cache); !os.IsNotExist(err) {
		t.Fatal("cache survived clear")
	}
}

func TestAttachmentClearOrphanedCacheOutsideRoom(t *testing.T) {
	e := engine{cache: t.TempDir(), session: &session{}}
	path := filepath.Join(e.cache, "leftover.cipher")
	ok(t, os.WriteFile(path, []byte("ciphertext"), 0600))
	if _, err := e.handle(t.Context(), command{Op: "clearCache", Args: args{Entry: "previous", Revision: "retired"}}); err == nil {
		t.Fatal("stale room cleared cache")
	}
	_, err := e.handle(t.Context(), command{Op: "clearCache"})
	ok(t, err)
	if _, err = os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("orphaned ciphertext retained")
	}
}

func TestAttachmentCatalogEventsRevokeAndReconnect(t *testing.T) {
	s := attachmentFixture(t)
	v := fixtureFile(s, 66, 1)
	ok(t, s.register(v))
	var streams atomic.Int32
	hints := make(chan string, 2)
	state := make(chan string, 8)
	s.notify = func(name string, data any) {
		if name == "transfer" {
			select {
			case state <- data.(obj)["state"].(string):
			default:
			}
		}
	}
	var revision atomic.Uint64
	revision.Store(1)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Chirp-Entry") != "entry_a" {
			w.WriteHeader(400)
			return
		}
		if r.URL.Path == "/events" {
			w.Header().Set("Content-Type", "text/event-stream")
			fmt.Fprint(w, "event: state\ndata: {\"room_id\":\"room_one\",\"server_id\":\"server\",\"revision\":1}\n\n")
			w.(http.Flusher).Flush()
			if streams.Add(1) == 1 {
				return
			}
			for {
				select {
				case <-r.Context().Done():
					return
				case event := <-hints:
					fmt.Fprint(w, event)
					w.(http.Flusher).Flush()
				}
			}
		}
		rev := revision.Load()
		phase := "reserved"
		if rev > 1 {
			phase = "completed"
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(fileCatalog{fileHint: fileHint{"server", s.room, rev}, Files: []remoteFile{fixtureRemote(v, phase, rev)}})
	}))
	defer func() { s.cancel(); s.workers.Wait(); server.Close() }()
	s.base = server.URL
	s.workers.Go(s.watch)
	s.workers.Go(s.catalogLoop)
	next := func(expect string) {
		t.Helper()
		timeout := time.After(3 * time.Second)
		for {
			select {
			case got := <-state:
				if got == expect {
					return
				}
			case <-timeout:
				t.Fatalf("catalog did not reach %s", expect)
			}
		}
	}
	next("reserved")
	revision.Store(2)
	hints <- "event: state\ndata: {\"room_id\":\"room_one\",\"server_id\":\"server\",\"revision\":2}\n\n"
	next("completed")
	hints <- "event: revoked\ndata: {}\n\n"
	select {
	case <-s.ctx.Done():
	case <-time.After(3 * time.Second):
		t.Fatal("SSE revocation retained entry")
	}
	if streams.Load() < 2 {
		t.Fatal("event stream did not reconnect")
	}
}

func TestAttachmentImmutableSealing(t *testing.T) {
	s := attachmentFixture(t)
	v := fixtureFile(s, 70, 4)
	v.source = filepath.Join(t.TempDir(), "input")
	ok(t, s.register(v))
	ok(t, os.WriteFile(v.source, []byte("old!"), 0600))
	ok(t, v.prepare(t.Context()))
	digest := v.d.Info.Digest
	ok(t, os.WriteFile(v.source, []byte("new!"), 0600))
	ok(t, v.prepare(t.Context()))
	var out bytes.Buffer
	ok(t, v.decrypt(t.Context(), &out))
	if out.String() != "old!" || v.d.Info.Digest != digest {
		t.Fatal("sealed source reopened")
	}
	bad := fixtureFile(s, 71, 4)
	bad.source = filepath.Join(t.TempDir(), "short")
	ok(t, s.register(bad))
	ok(t, os.WriteFile(bad.source, []byte("x"), 0600))
	if err := bad.prepare(t.Context()); err == nil {
		t.Fatal("short source accepted")
	}
	ok(t, os.WriteFile(bad.source, []byte("new!"), 0600))
	if err := bad.prepare(t.Context()); err == nil {
		t.Fatal("key reused after failed preparation")
	}
}

func TestAttachmentRetryAfterAndCancellation(t *testing.T) {
	begin := time.Now()
	attempts := 0
	err := retryAttachment(t.Context(), func(context.Context) error {
		attempts++
		if attempts == 1 {
			return &apiError{code: "RATE_LIMITED", status: 429, retryAfter: 450 * time.Millisecond}
		}
		return nil
	})
	ok(t, err)
	if attempts != 2 || time.Since(begin) < 450*time.Millisecond {
		t.Fatal("Retry-After ignored")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 80*time.Millisecond)
	defer cancel()
	attempts = 0
	err = retryAttachment(ctx, func(context.Context) error {
		attempts++
		return &apiError{code: "BUSY", status: 503, retryAfter: time.Second}
	})
	if err == nil || attempts != 1 {
		t.Fatal("retry exceeded deadline")
	}
	if retryableAttachment(errors.New("ATTACHMENT_INTEGRITY")) {
		t.Fatal("retried integrity error")
	}
}

func TestAttachmentInterruptedHTTPBodyRetries(t *testing.T) {
	var calls atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if calls.Add(1) == 1 {
			w.Header().Set("Content-Length", "200")
			fmt.Fprint(w, "{")
			return
		}
		fmt.Fprint(w, `{"ok":true}`)
	}))
	defer server.Close()
	var out struct{ OK bool }
	err := retryAttachment(t.Context(), func(ctx context.Context) error {
		_, err := request(ctx, "request", "GET", server.URL, nil, "", nil, &out, 400)
		return err
	})
	ok(t, err)
	if !out.OK || calls.Load() != 2 {
		t.Fatal("truncated response did not recover")
	}
}

func TestAttachmentAdmissionBounds(t *testing.T) {
	s := attachmentFixture(t)
	for i := 0; i < 1000; i++ {
		ok(t, s.register(fixtureFile(s, i, 0)))
	}
	if err := s.register(fixtureFile(s, 1001, 0)); err == nil {
		t.Fatal("retained more than 1000 file keys")
	}
	first := s.file(fmt.Sprintf("%032x", 0))
	s.discard(first)
	if err := s.register(fixtureFile(s, 0, 0)); !errors.Is(err, errDuplicateFile) {
		t.Fatal("retired descriptor resurrected")
	}
	if err := s.register(fixtureFile(s, 1001, 0)); err == nil {
		t.Fatal("terminal metadata bypassed entry limit")
	}
	if s.reserved != 999*int64(16) {
		t.Fatal("incorrect charge for empty records")
	}
}

func TestAttachmentFileIntegrityBeforePublication(t *testing.T) {
	s := attachmentFixture(t)
	v := fixtureFile(s, 82, 6)
	v.source = filepath.Join(t.TempDir(), "original")
	ok(t, s.register(v))
	ok(t, os.WriteFile(v.source, []byte("source"), 0600))
	ok(t, v.prepare(t.Context()))
	sealed, err := os.ReadFile(v.cache)
	ok(t, err)
	sealed[2] ^= 1
	ok(t, os.WriteFile(v.cache, sealed, 0600))
	v.d.Info.Digest = fmt.Sprintf("%x", sha256.Sum256(sealed))
	path := filepath.Join(t.TempDir(), "corrupt.jpg")
	if err = v.download(t.Context(), path); !errors.Is(err, errAttachmentIntegrity) || retryableAttachment(err) {
		t.Fatal("damaged record did not report an integrity failure", err)
	}
	entries, err := os.ReadDir(filepath.Dir(path))
	ok(t, err)
	if len(entries) != 0 {
		t.Fatal("plaintext left after failed export")
	}
}

func TestAttachmentIntegrityResponseClassification(t *testing.T) {
	s := attachmentFixture(t)
	v := fixtureFile(s, 405, 8)
	ok(t, s.register(v))
	body := bytes.Repeat([]byte{1}, int(v.d.Info.cipherSize()))
	v.d.Info.Digest = fmt.Sprintf("%x", sha256.Sum256(body))
	revokedBlock := make([]byte, 128<<10+1)
	var revokedReads atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mode := strings.Split(r.URL.Path, "/")[1]
		w.Header().Set("Content-Type", "application/octet-stream")
		switch mode {
		case "ignored-range":
			_, _ = w.Write(body[:3])
			return
		case "forbidden":
			if revokedReads.Add(1) == 1 {
				http.ServeContent(w, r, "chunk", time.Time{}, bytes.NewReader(revokedBlock))
				return
			}
			w.WriteHeader(http.StatusForbidden)
			return
		case "wrong-key":
			if strings.Contains(r.URL.Path, "/chunks/") {
				http.ServeContent(w, r, "chunk", time.Time{}, bytes.NewReader(body))
				return
			}
			remote := fixtureRemote(v, "completed", 1)
			remote.Hashes = []string{v.d.Info.Digest}
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(remote)
			return
		}
		w.Header().Set("Content-Range", "bytes 0-2/3")
		payload := body[:3]
		switch mode {
		case "short", "stream-short":
			payload = body[:2]
		case "long", "stream-long":
			payload = body
		case "body-ended":
			w.Header().Set("Content-Length", "3")
			payload = body[:2]
		case "wrong-type":
			w.Header().Set("Content-Type", "text/plain")
		case "missing-range":
			w.Header().Del("Content-Range")
		case "wrong-start":
			w.Header().Set("Content-Range", "bytes 1-2/3")
		case "wrong-end":
			w.Header().Set("Content-Range", "bytes 0-1/3")
		case "wrong-total":
			w.Header().Set("Content-Range", "bytes 0-2/4")
		case "duplicate-range":
			w.Header().Add("Content-Range", "bytes 1-2/3")
		}
		w.WriteHeader(http.StatusPartialContent)
		if strings.HasPrefix(mode, "stream-") {
			w.(http.Flusher).Flush()
		}
		_, _ = w.Write(payload)
	}))
	defer server.Close()
	for _, path := range []string{"short", "long", "stream-short", "stream-long", "body-ended", "wrong-type", "ignored-range", "missing-range", "wrong-start", "wrong-end", "wrong-total", "duplicate-range"} {
		t.Run(path, func(t *testing.T) {
			v.base = server.URL + "/" + path
			want := errAttachmentIntegrity
			switch path {
			case "body-ended":
				want = io.ErrUnexpectedEOF
			case "wrong-type":
				want = invalid
			}
			err := v.chunkRange(t.Context(), 0, 0, 3, make([]byte, 3))
			if !errors.Is(err, want) || retryableAttachment(err) != (path == "body-ended") {
				t.Fatalf("got %v, want %v", err, want)
			}
		})
	}
	v.base = server.URL + "/forbidden"
	err := v.chunk(t.Context(), 0, make([]byte, len(revokedBlock)))
	var status *apiError
	if !errors.As(err, &status) || status.status != 403 || revokedReads.Load() != 2 {
		t.Fatalf("mid-block revocation made %d requests and returned %v", revokedReads.Load(), err)
	}
	v.base = server.URL + "/wrong-key"
	e := engine{session: &session{}}
	e.fileScope.Store(s)
	_, err = e.handle(t.Context(), command{Op: "prepareExport", Args: args{ID: v.d.Info.ID, Entry: s.entry, Revision: s.revision}})
	if err == nil || err.Error() != "ATTACHMENT_INTEGRITY" || retryableAttachment(err) {
		t.Fatal("transfer accepted an invalid AEAD record with a matching file and chunk hash", err)
	}
	if _, err := os.Stat(v.cache); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("unauthenticated ciphertext was retained", err)
	}
}
