package store

import (
	"errors"
	"testing"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testdb"
)

func TestMaintenancePreservesOnlyCommittedWorkAcrossRestart(t *testing.T) {
	ctx := t.Context()
	path := testdb.Path(t)
	db, err := Open(ctx, path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	admin := operationAdminSession(t, db)
	a, _ := addTestMember(t, db, "Alice")
	b, _ := addTestMember(t, db, "Bob")
	const room = DefaultRoomID
	live, err := db.JoinRoom(ctx, a, room, 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	candidate, err := db.ReserveRoom(ctx, b, room, 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = db.SetMaintenance(ctx, "invalid", 0, 1); !errors.Is(err, ErrAdminSession) {
		t.Fatal("session must be checked by the writer", err)
	}
	state, admissions := db.Changes().State(), db.Changes().Admissions()
	w, err := db.SetMaintenance(ctx, admin, 0, 1)
	if err != nil || !w.Active || w.Revision != 1 || w.DeadlineAt-w.StartedAt != 60 {
		t.Fatal(w, err)
	}
	for _, changed := range []<-chan struct{}{state, admissions} {
		select {
		case <-changed:
		default:
			t.Fatal("maintenance did not wake subscribers")
		}
	}
	if _, err = db.JoinRoom(ctx, b, room, 1, 0); !errors.Is(err, ErrMaintenance) {
		t.Fatal(err)
	}
	if _, err = db.ReserveRoom(ctx, b, room, 2, 0); !errors.Is(err, ErrMaintenance) {
		t.Fatal(err)
	}
	if err = db.CommitReservation(ctx, room, b, candidate.EntryID, []string{live.Identity()}); !errors.Is(err, ErrMaintenance) {
		t.Fatal(err)
	}
	if err := db.CheckJoinStart(ctx, a, room, 1); err != nil {
		t.Fatal(err)
	}
	if err := db.CheckJoinStart(ctx, a, room, 2); !errors.Is(err, ErrMaintenance) {
		t.Fatal(err)
	}
	if retry, err := db.JoinRoom(ctx, a, room, 1, 0); err != nil || retry.EntryID != live.EntryID {
		t.Fatal("committed retry", err)
	}
	if err = db.TouchAdmission(ctx, room, live.Identity()); err != nil {
		t.Fatal(err)
	}
	if err = db.LeaveRoom(ctx, a, room, live.EntryID); err != nil {
		t.Fatal(err)
	}
	if _, err = db.db.ExecContext(ctx, "UPDATE maintenance_window SET started_at=1,deadline_at=61"); err != nil {
		t.Fatal(err)
	}
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}
	reopened, err := Open(ctx, path)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	if _, err = reopened.JoinRoom(ctx, b, room, 2, 0); !errors.Is(err, ErrMaintenance) {
		t.Fatal("deadline or restart reopened admissions", err)
	}
	extended, err := reopened.SetMaintenance(ctx, admin, w.Revision, 1440)
	if err != nil || extended.StartedAt != 1 || !extended.Active {
		t.Fatal(extended, err)
	}
	if _, err = reopened.SetMaintenance(ctx, admin, w.Revision, 0); !errors.Is(err, ErrWindowChanged) {
		t.Fatal("stale window accepted", err)
	}
	off, err := reopened.SetMaintenance(ctx, admin, extended.Revision, 0)
	if err != nil || off.Active || off.StartedAt != 0 || off.DeadlineAt != 0 {
		t.Fatal(off, err)
	}
	if err = reopened.CommitReservation(ctx, room, b, candidate.EntryID, nil); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("cancelled reservation revived", err)
	}
	if _, err = reopened.JoinRoom(ctx, b, room, 2, 0); err != nil {
		t.Fatal(err)
	}
}

func TestMaintenanceSerializesWithReservationsAndOtherOperators(t *testing.T) {
	ctx := t.Context()
	db, err := Open(ctx, testdb.Path(t))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	admin := operationAdminSession(t, db)
	m, _ := addTestMember(t, db, "Member")
	start := make(chan struct{})
	writers := make(chan error, 2)
	reservation := make(chan error, 1)
	for _, minutes := range []int{1, 5} {
		go func() { <-start; _, err := db.SetMaintenance(ctx, admin, 0, minutes); writers <- err }()
	}
	go func() { <-start; _, err := db.ReserveRoom(ctx, m, DefaultRoomID, 1, 0); reservation <- err }()
	close(start)
	a, b, r := <-writers, <-writers, <-reservation
	if a != nil {
		a, b = b, a
	}
	if a != nil || !errors.Is(b, ErrWindowChanged) || r != nil && !errors.Is(r, ErrMaintenance) {
		t.Fatal(a, b, r)
	}
	stats, err := db.RuntimeStats(ctx)
	if err != nil || stats.Reservations != 0 || !stats.Maintenance.Active || stats.Maintenance.Revision != 1 {
		t.Fatal(stats, err)
	}
}
