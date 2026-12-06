package adminhttp

import (
	"context"
	"database/sql"
	"errors"
	"log/slog"
	"slices"
	"strings"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/group"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/room"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testclient"
)

func runOneCleanup(t *testing.T, db *store.Store, media room.AdminBackend, control group.Control) {
	t.Helper()
	if worked, err := runCleanup(t.Context(), db, media, control, slog.Default()); err != nil || !worked {
		t.Fatalf("cleanup ran=%v err=%v", worked, err)
	}
}

func TestEndTracksExactEntriesAndRetriesAfterRestart(t *testing.T) {
	db, media, h := newAdminTestServer(t)
	ctx := t.Context()
	a, token, err := testclient.AddMember(ctx, db, "Alice")
	if err != nil {
		t.Fatal(err)
	}
	b, _, err := testclient.AddMember(ctx, db, "Bob")
	if err != nil {
		t.Fatal(err)
	}
	old, err := db.JoinRoom(ctx, a, "friends", 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	reservation, err := db.ReserveRoom(ctx, b, "friends", 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	proposed := store.AdminOperation{Kind: store.EndRoomCall, RoomID: "friends"}
	for _, id := range []string{old.Identity(), reservation.Identity()} {
		if inactive, err := db.AdminTargetInactive(ctx, proposed, id); err != nil || inactive {
			t.Fatal("cleanup must skip an active grant", err)
		}
	}
	response := adminRequest(t, h, "POST", "/admin/api/rooms/friends/end", "{}", 202)
	op := decodeAdmin[store.AdminOperation](t, response)
	if op.Kind != "end_room" || op.TargetCount != 2 || !op.DatabaseCommitted || op.Status != "pending" {
		t.Fatal(op)
	}
	if ok, err := db.ReservationAllowed(ctx, "friends", b, reservation.EntryID); err != nil || ok {
		t.Fatal("old reservation remains", err)
	}
	newEntry, err := db.JoinRoom(ctx, a, "friends", 2, 0)
	if err != nil {
		t.Fatal(err)
	}

	// The old reservation needs only group cleanup. The old active entry
	// needs both. Neither target can be replaced with a current room roster.
	var targets []string
	control := controlFunc(func(_ context.Context, action, roomID, identity string) error {
		if action != "remove" || roomID != "friends" {
			return errors.New("unexpected whole-room action")
		}
		targets = append(targets, identity)
		return nil
	})
	media.err = errors.New("private media diagnostics")
	runOneCleanup(t, db, media, control)
	if len(targets) != 2 || !slices.Contains(targets, old.Identity()) || !slices.Contains(targets, reservation.Identity()) ||
		!slices.Equal(media.removes, []string{old.Identity()}) || media.ends != 0 {
		t.Fatal(targets, media.removes, media.ends)
	}
	list := adminRequest(t, h, "GET", "/admin/api/operations", "", 200)
	for _, private := range []string{token, old.Identity(), reservation.Identity(), a.LoginID, media.err.Error()} {
		if strings.Contains(list.Body.String(), private) {
			t.Fatal("operation response included private target material")
		}
	}
	result := decodeAdmin[struct {
		Operations []store.AdminOperation `json:"operations"`
	}](t, list)
	if len(result.Operations) != 1 || !result.Operations[0].GroupDone || result.Operations[0].MediaDone {
		t.Fatal(result)
	}

	path := db.Path()
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}
	db, err = store.Open(ctx, path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	allowRetry(t, db, op.ID)
	media.err = nil
	workerCtx, stop := context.WithCancel(ctx)
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		MonitorOperations(workerCtx, db, media, control, slog.Default())
	}()
	// Join before inspecting fake media, even when the test fails.
	defer func() { stop(); <-stopped }()
	deadline := time.Now().Add(5 * time.Second)
	for {
		current, err := db.AdminOperation(ctx, op.ID)
		if err != nil {
			t.Fatal(err)
		}
		if current.Status == "completed" {
			if !current.GroupDone || !current.MediaDone || current.Attempts != 2 || current.LastFailureAt == 0 || current.NextRetryAt != 0 {
				t.Fatal(current)
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("restart did not finish queued operation", current)
		}
		time.Sleep(10 * time.Millisecond)
	}
	stop()
	<-stopped
	if len(targets) != 2 || !slices.Equal(media.removes, []string{old.Identity(), old.Identity()}) || media.ends != 0 {
		t.Fatal("retry repeated completed work or changed targets", targets, media.removes)
	}
	if ok, err := db.AdmissionAllowed(ctx, "friends", newEntry.Identity()); err != nil || !ok {
		t.Fatal("cleanup affected rejoin", err)
	}
}

func allowRetry(t *testing.T, db *store.Store, id string) {
	t.Helper()
	raw, err := sql.Open("sqlite", db.Path())
	if err != nil {
		t.Fatal(err)
	}
	defer raw.Close()
	if _, err = raw.ExecContext(t.Context(), "UPDATE admin_operations SET next_retry_at=0 WHERE id=?", id); err != nil {
		t.Fatal(err)
	}
}

func TestManualCleanupOnlyRepeatsOutstandingStage(t *testing.T) {
	db, media, h := newAdminTestServer(t)
	m, _, err := testclient.AddMember(t.Context(), db, "Alice")
	if err != nil {
		t.Fatal(err)
	}
	a, err := db.JoinRoom(t.Context(), m, "friends", 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	response := adminRequest(t, h, "DELETE", "/admin/api/rooms/friends/participants/"+a.Identity(), "", 202)
	op := decodeAdmin[store.AdminOperation](t, response)
	path := response.Header().Get("Location")
	adminRequest(t, h, "POST", path+"/retry", "{}", 409)
	adminRequest(t, h, "POST", "/admin/api/operations/unknown/retry", "{}", 404)
	groupErr := errors.New("group unavailable")
	control := controlFunc(func(_ context.Context, action, roomID, identity string) error {
		if action != "remove" || roomID != "friends" || identity != a.Identity() {
			t.Fatal("wrong group target")
		}
		return groupErr
	})
	for range 5 {
		allowRetry(t, db, op.ID)
		runOneCleanup(t, db, media, control)
	}
	failed := decodeAdmin[store.AdminOperation](t, adminRequest(t, h, "GET", path, "", 200))
	if failed.Status != "needs_attention" || failed.GroupDone || !failed.MediaDone || failed.Attempts != 5 {
		t.Fatal(failed)
	}
	adminRequest(t, h, "POST", path+"/retry", `{"room":"other"}`, 400)
	manual := decodeAdmin[store.AdminOperation](t, adminRequest(t, h, "POST", path+"/retry", "{}", 202))
	if manual.Status != "pending" || manual.ID != op.ID || manual.Attempts != 5 {
		t.Fatal(manual)
	}
	groupErr = nil
	runOneCleanup(t, db, media, control)
	done := decodeAdmin[store.AdminOperation](t, adminRequest(t, h, "GET", path, "", 200))
	if done.Status != "completed" || done.Attempts != 6 || len(media.removes) != 1 {
		t.Fatal(done, media.removes)
	}
	adminRequest(t, h, "POST", path+"/retry", "{}", 409)
}
