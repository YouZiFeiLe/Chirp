package store

import (
	"errors"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testdb"
	"testing"
)

func TestRoomReservationIsolatedUntilCommitted(t *testing.T) {
	ctx := t.Context()
	path := testdb.Path(t)
	db, err := Open(ctx, path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	testdb.SeedRooms(t, path)
	a, _, err := db.AddMember(ctx, "Alice")
	if err != nil {
		t.Fatal(err)
	}
	c, _, err := db.AddMember(ctx, "Carol")
	if err != nil {
		t.Fatal(err)
	}
	old, err := db.JoinRoom(ctx, c, "room-2", 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	live, err := db.JoinRoom(ctx, a, "friends", 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	reserve := func(seq int64) RoomAdmission {
		t.Helper()
		q, err := db.ReserveRoom(ctx, c, "friends", seq, 0)
		if err != nil {
			t.Fatal(err)
		}
		return q
	}
	admitted := func(q RoomAdmission, want bool) {
		t.Helper()
		ok, err := db.AdmissionAllowed(ctx, q.RoomID, q.Identity())
		if err != nil || ok != want {
			t.Fatalf("admission %s: %v %v", q.RoomID, ok, err)
		}
	}
	first := reserve(2)
	if again := reserve(2); again != first {
		t.Fatal("a retry created another reservation")
	}
	latest := reserve(3)
	if err := db.CancelReservation(ctx, c, "friends", first.EntryID); err != nil {
		t.Fatal(err)
	}
	if _, err := db.JoinRoom(ctx, c, "room-3", 2, 0); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("stale join displaced newer reservation", err)
	}
	if ok, err := db.ReservationAllowed(ctx, "friends", c, latest.EntryID); err != nil || !ok {
		t.Fatal("lost the later reservation", err)
	}
	admitted(old, true)
	admitted(latest, false)
	if err := db.TouchAdmission(ctx, "friends", latest.Identity()); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("reservation renewed as a member", err)
	}
	if err := db.LeaveRoom(ctx, a, "friends", live.EntryID); err != nil {
		t.Fatal(err)
	}
	if err := db.CommitReservation(ctx, "friends", c, latest.EntryID, []string{live.Identity()}); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("committed a removed resident", err)
	}
	admitted(old, true)
	admitted(latest, false)
	live, err = db.JoinRoom(ctx, a, "friends", 2, 0)
	if err != nil {
		t.Fatal(err)
	}
	if err := db.CommitReservation(ctx, "friends", c, latest.EntryID, []string{live.Identity()}); err != nil {
		t.Fatal(err)
	}
	admitted(old, false)
	admitted(latest, true)
	admitted(live, true)
	if ok, err := db.ReservationAllowed(ctx, "friends", c, latest.EntryID); err != nil || ok {
		t.Fatal("reservation survived commit", err)
	}
	retry, err := db.JoinRoom(ctx, c, "friends", 3, 0)
	if err != nil || retry.EntryID != latest.EntryID {
		t.Fatal("committed admission retry changed identity", err)
	}
	next := reserve(4)
	if _, err := db.SetRoomPassword(ctx, "friends", "new-room-password"); err != nil {
		t.Fatal(err)
	}
	if err := db.CommitReservation(ctx, "friends", c, next.EntryID, []string{live.Identity()}); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("old password proof survived commit", err)
	}
	admitted(latest, true)
}
