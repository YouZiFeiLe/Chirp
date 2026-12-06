package httpapi

import (
	"bytes"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"log/slog"
	"strings"
	"testing"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func readReport(t *testing.T, f *attachmentAPIFixture, viewer int, id string) attachmentResponse {
	t.Helper()
	raw := f.request(t, viewer, "GET", f.base(id), nil, 200).Body.Bytes()
	var a attachmentResponse
	if err := json.Unmarshal(raw, &a); err != nil {
		t.Fatal(err)
	}
	return a
}

func TestAttachmentSummaryOnlyForCurrentSenderEntry(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("b", 32)
	data := make([]byte, 64)
	completeDeliveryFixture(t, f, id, data, []string{f.entries[0].Identity(), f.entries[1].Identity(), f.entries[2].Identity()})
	list := strings.TrimSuffix(f.base(""), "/")
	for _, path := range []string{list, f.base(id)} {
		raw := f.request(t, 1, "GET", path, nil, 200).Body.Bytes()
		if bytes.Contains(raw, []byte(`"delivery"`)) || bytes.Contains(raw, []byte(`"server_copy"`)) {
			t.Fatal("recipient saw sender fields")
		}
	}
	check := func(want store.DeliverySummary, copyState string) {
		t.Helper()
		a := readReport(t, f, 0, id)
		if a.Delivery == nil || *a.Delivery != want || a.ServerCopy != copyState {
			t.Fatalf("detail delivery=%+v copy=%q, want %+v and %q", a.Delivery, a.ServerCopy, want, copyState)
		}
		raw := f.request(t, 0, "GET", list, nil, 200).Body.Bytes()
		for _, entry := range f.entries {
			if bytes.Contains(raw, []byte(entry.Identity())) {
				t.Fatal("catalog exposed an entry identity")
			}
		}
		var catalog struct{ Attachments []attachmentResponse }
		if err := json.Unmarshal(raw, &catalog); err != nil || len(catalog.Attachments) != 1 {
			t.Fatal("invalid catalog", err)
		}
		item := catalog.Attachments[0]
		if item.Delivery == nil || *item.Delivery != want || item.Revision != a.Revision || item.ServerCopy != "" {
			t.Fatalf("catalog disagrees with detail, got %+v", item)
		}
	}
	check(store.DeliverySummary{Pending: 2}, "")
	sum := sha256.Sum256(data)
	body := []byte(`{"ciphertext_sha256":"` + hex.EncodeToString(sum[:]) + `"}`)
	for range 2 {
		f.request(t, 1, "POST", f.base(id)+"/received", body, 200)
	}
	check(store.DeliverySummary{Received: 1, Pending: 1}, "")
	if err := f.db.LeaveRoom(t.Context(), f.members[2], store.DefaultRoomID, f.entries[2].EntryID); err != nil {
		t.Fatal(err)
	}
	if err := f.files.reconcile(t.Context()); err != nil {
		t.Fatal(err)
	}
	check(store.DeliverySummary{Received: 1, Skipped: 1}, "removed")
	if a := readReport(t, f, 1, id); a.Delivery != nil || a.ServerCopy != "" {
		t.Fatal("terminal detail leaked sender fields")
	}
	reentry, err := f.db.JoinRoom(t.Context(), f.members[0], store.DefaultRoomID, 2, 0)
	if err != nil {
		t.Fatal(err)
	}
	f.request(t, 0, "GET", list, nil, 404)
	f.request(t, 0, "GET", f.base(id), nil, 404)
	f.entries[0] = reentry
	f.request(t, 0, "GET", f.base(id), nil, 404)
	if raw := f.request(t, 0, "GET", list, nil, 200).Body.Bytes(); bytes.Contains(raw, []byte(id)) {
		t.Fatal("new entry inherited an old delivery")
	}
}

func TestAttachmentSummaryExpiryAndConfirmedCleanup(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("a", 32)
	f.create(t, id, make([]byte, 32))
	db, err := sql.Open("sqlite", f.db.Path())
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec("UPDATE room_attachments SET expires_at=1 WHERE id=?", id); err != nil {
		t.Fatal(err)
	}
	a := readReport(t, f, 0, id)
	if a.State != store.AttachmentExpired || a.Delivery == nil || *a.Delivery != (store.DeliverySummary{Skipped: 1}) || a.ServerCopy != "cleanup_pending" {
		t.Fatalf("expired delivery while storage exists: %+v", a)
	}
	if err := f.files.reconcile(t.Context()); err != nil {
		t.Fatal(err)
	}
	if a := readReport(t, f, 0, id); a.ServerCopy != "removed" {
		t.Fatal("cleanup unconfirmed", a)
	}
	if _, err := db.Exec("UPDATE room_attachments SET terminal_at=1 WHERE id=?", id); err != nil {
		t.Fatal(err)
	}
	if err := f.files.sweep(t.Context(), slog.Default()); err != nil {
		t.Fatal(err)
	}
	f.request(t, 0, "GET", f.base(id), nil, 404)
}

func TestAttachmentSummaryDoesNotClaimRemovalDuringDownload(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("c", 32)
	data := make([]byte, 128<<10)
	completeDeliveryFixture(t, f, id, data, []string{f.entries[1].Identity()})
	sum := sha256.Sum256(data)
	body := []byte(`{"ciphertext_sha256":"` + hex.EncodeToString(sum[:]) + `"}`)
	f.downloadWithChange(id, func() {
		f.request(t, 1, "POST", f.base(id)+"/received", body, 200)
		if a := readReport(t, f, 0, id); a.State != store.AttachmentDelivered || a.ServerCopy == "removed" {
			t.Fatal("cleanup still deferred", a)
		}
	})
	if a := readReport(t, f, 0, id); a.ServerCopy != "removed" {
		t.Fatal("last reader did not reclaim the file", a)
	}
}

func TestAttachmentSummaryCountsEmptyAndCancelledAudiences(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	empty := strings.Repeat("d", 32)
	completeDeliveryFixture(t, f, empty, make([]byte, 32), nil)
	if a := readReport(t, f, 0, empty); a.Delivery == nil || *a.Delivery != (store.DeliverySummary{}) {
		t.Fatal("empty audience counted the sender", a)
	}
	cancelled := strings.Repeat("e", 32)
	f.create(t, cancelled, make([]byte, 32))
	f.request(t, 0, "POST", f.base(cancelled)+"/cancel", nil, 200)
	if a := readReport(t, f, 0, cancelled); a.State != store.AttachmentCancelled || a.Delivery == nil || *a.Delivery != (store.DeliverySummary{Skipped: 1}) {
		t.Fatal("cancelled object still awaiting receipts", a)
	}
}
