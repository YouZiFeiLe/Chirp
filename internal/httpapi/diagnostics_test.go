package httpapi

import (
	"bytes"
	"database/sql"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func readDiagnostics(t *testing.T, f *attachmentAPIFixture, viewer int) store.ClientDiagnostics {
	t.Helper()
	w := f.request(t, viewer, "GET", "/v1/diagnostics", nil, 200)
	if w.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("diagnostics must not be cached")
	}
	raw := w.Body.Bytes()
	var d store.ClientDiagnostics
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&d); err != nil {
		t.Fatal(err)
	}
	return d
}

func TestDiagnosticsObserveOnlyOwnLoginEntryAndTransfers(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	ctx := t.Context()
	device, err := f.db.LoginDevice(ctx, f.members[0].ID, f.members[0].LoginID)
	if err != nil {
		t.Fatal(err)
	}
	before := time.Now().Unix()
	d := readDiagnostics(t, f, 0)
	if d.ServerTime < before || d.ServerTime > time.Now().Unix() || d.CredentialExpiresAt != f.members[0].CredentialExpiresAt ||
		d.DeviceExpiresAt != device.Certificates[len(device.Certificates)-1].NotAfter {
		t.Fatalf("wrong absolute deadlines %+v", d)
	}
	want := store.AdmissionDiagnostics{
		RoomID: store.DefaultRoomID, EntryID: f.entries[0].EntryID,
		ExpiresAt: f.entries[0].ExpiresAt, AttachmentStream: "connected",
	}
	if d.Admission == nil || *d.Admission != want {
		t.Fatalf("admission %+v, want %+v", d.Admission, want)
	}
	data := make([]byte, 32)
	f.create(t, strings.Repeat("1", 32), data)
	paused := strings.Repeat("2", 32)
	f.create(t, paused, data)
	f.request(t, 0, "POST", f.base(paused)+"/pause", nil, 200)
	completeDeliveryFixture(t, f, strings.Repeat("3", 32), data, []string{f.entries[1].Identity()})
	want.Uploads, want.PausedUploads = 1, 1
	if got := readDiagnostics(t, f, 0).Admission; got == nil || *got != want {
		t.Fatalf("sender %+v, want %+v", got, want)
	}
	for i, pending := range map[int]int{1: 1, 2: 0} {
		got := readDiagnostics(t, f, i).Admission
		if got == nil || got.EntryID != f.entries[i].EntryID || got.Uploads != 0 || got.PausedUploads != 0 || got.PendingDownloads != pending {
			t.Fatalf("unexpected diagnostics for viewer %d: %+v", i, got)
		}
	}
	f.disconnects[0]()
	if got := readDiagnostics(t, f, 0).Admission.AttachmentStream; got != "grace" {
		t.Fatal("expected grace", got)
	}
	feed := f.files.feed
	feed.mu.Lock()
	feed.disconnected[f.entries[0].Identity()] = time.Now().Add(-attachmentDisconnectGrace)
	feed.mu.Unlock()
	if got := readDiagnostics(t, f, 0).Admission.AttachmentStream; got != "disconnected" {
		t.Fatal("diagnostics extended the grace period", got)
	}
	if err := f.db.LeaveRoom(ctx, f.members[0], store.DefaultRoomID, f.entries[0].EntryID); err != nil {
		t.Fatal(err)
	}
	if got := readDiagnostics(t, f, 0); got.Admission != nil {
		t.Fatal("reported a departed entry", got)
	}
}

func TestDiagnosticsRequireCurrentLoginAndIgnoreExpiredAdmission(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	f.request(t, 0, "GET", "/v1/diagnostics?member=other", nil, 400)
	if _, err := f.db.ClientDiagnostics(t.Context(), f.tokens[1], f.members[0]); !errors.Is(err, store.ErrNotFound) {
		t.Fatal("mismatched bearer", err)
	}
	db, err := sql.Open("sqlite", f.db.Path())
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec("UPDATE room_admissions SET expires_at=1 WHERE member_id=?", f.members[0].ID); err != nil {
		t.Fatal(err)
	}
	if got := readDiagnostics(t, f, 0); got.Admission != nil {
		t.Fatal("reported expired admission", got)
	}
	if _, err := db.Exec("UPDATE members SET credential_expires_at=1 WHERE id=?", f.members[0].ID); err != nil {
		t.Fatal(err)
	}
	f.request(t, 0, "GET", "/v1/diagnostics", nil, 401)
	if _, err := db.Exec("DELETE FROM member_identities WHERE member_id=?", f.members[1].ID); err != nil {
		t.Fatal(err)
	}
	f.request(t, 1, "GET", "/v1/diagnostics", nil, 403)
}
