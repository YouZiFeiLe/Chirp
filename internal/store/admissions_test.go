package store

import (
	"context"
	"errors"
	"sync"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testdb"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

func TestAdmissionSequenceScopeExpiryAndLoginReplacement(t *testing.T) {
	ctx := context.Background()
	dsn := testdb.Path(t)
	db, err := Open(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	testdb.SeedRooms(t, dsn)
	account := approvedAccount(t, db)
	device := testidentity.New("admission-replacement")
	login := activateIdentity(t, db, account, device)
	m, token := login.Member, login.Credential
	first, err := db.JoinRoom(ctx, m, "friends", 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	retry, err := db.JoinRoom(ctx, m, "friends", 1, 0)
	if err != nil || retry.EntryID != first.EntryID {
		t.Fatal("join retry was not idempotent", err)
	}
	if _, err := db.JoinRoom(ctx, m, "room-2", 1, 0); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("same sequence crossed rooms", err)
	}
	second, err := db.JoinRoom(ctx, m, "room-2", 2, 0)
	if err != nil {
		t.Fatal(err)
	}
	if err := db.LeaveRoom(ctx, m, "friends", first.EntryID); err != nil {
		t.Fatal(err)
	}
	for _, attempt := range []struct {
		room, id string
		want     bool
	}{{"friends", first.Identity(), false}, {"room-2", first.Identity(), false}, {"friends", second.Identity(), false}, {"room-2", second.Identity(), true}} {
		allowed, err := db.AdmissionAllowed(ctx, attempt.room, attempt.id)
		if err != nil || allowed != attempt.want {
			t.Fatal("room/entry binding failed", attempt, err)
		}
	}
	if err := db.TouchAdmission(ctx, "friends", first.Identity()); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("old entry renewed", err)
	}
	if _, err := db.JoinRoom(ctx, m, "friends", 1, 0); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("delayed join displaced new room", err)
	}
	if _, err := db.RevokeAndTrack(ctx, operationAdminSession(t, db), EndRoomCall, "friends", ""); err != nil {
		t.Fatal(err)
	}
	if ok, _ := db.AdmissionAllowed(ctx, "room-2", second.Identity()); !ok {
		t.Fatal("ending another room revoked admission")
	}
	if _, err := db.db.ExecContext(ctx, "UPDATE room_admissions SET expires_at=? WHERE member_id=?", time.Now().Add(-time.Second).Unix(), m.ID); err != nil {
		t.Fatal(err)
	}
	if err := db.TouchAdmission(ctx, "room-2", second.Identity()); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("expired entry resurrected", err)
	}
	if _, err := db.JoinRoom(ctx, m, "room-2", 2, 0); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("retry resurrected an expired entry", err)
	}
	fresh, err := db.JoinRoom(ctx, m, "room-5", 3, 0)
	if err != nil {
		t.Fatal(err)
	}
	newer := activateIdentity(t, db, account, device).Member
	if _, err := db.MemberByCredential(ctx, token); !errors.Is(err, ErrNotFound) {
		t.Fatal("old credential valid")
	}
	if err := db.TouchAdmission(ctx, "room-5", fresh.Identity()); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("old login admission survived replacement")
	}
	last, err := db.JoinRoom(ctx, newer, "room-3", 1, 0)
	if err != nil {
		t.Fatal("new login did not reset sequence", err)
	}
	if err := db.LeaveRoom(ctx, m, "room-5", fresh.EntryID); err != nil {
		t.Fatal(err)
	}
	if ok, _ := db.AdmissionAllowed(ctx, "room-3", last.Identity()); !ok {
		t.Fatal("old login leave revoked new login")
	}
}
func TestConcurrentRoomSelectionHasOneMonotonicWinner(t *testing.T) {
	ctx := context.Background()
	dsn := testdb.Path(t)
	one, err := Open(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer one.Close()
	testdb.SeedRooms(t, dsn)
	two, err := Open(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer two.Close()
	m, _ := addTestMember(t, one, "Oliver")
	var wg sync.WaitGroup
	for i := range 20 {
		wg.Go(func() {
			db := one
			if i%2 == 0 {
				db = two
			}
			_, err := db.JoinRoom(ctx, m, []string{"friends", "room-2", "room-3", "room-4", "room-5"}[i%5], int64(i+1), 0)
			if err != nil && !errors.Is(err, ErrAdmissionChanged) {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	active, err := one.ActiveRoomMembers(ctx)
	if err != nil || len(active) != 1 || active[0].RoomID != "room-5" {
		t.Fatal("concurrent requests escaped unique room or sequence", active, err)
	}
	if _, err := two.JoinRoom(ctx, m, "friends", 19, 0); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("old request beat highest sequence", err)
	}
	rooms, err := one.Rooms(ctx)
	if err != nil || len(rooms) != 5 {
		t.Fatal("five rooms missing", err)
	}
	if _, err := one.RenameRoom(ctx, "room-6", "invalid"); !errors.Is(err, ErrNotFound) {
		t.Fatal("nonexistent room accepted")
	}
}

func TestAdmissionNotificationsFollowCommittedScope(t *testing.T) {
	db := openTestStore(t)
	admin := operationAdminSession(t, db)
	ctx := t.Context()
	m, _ := addTestMember(t, db, "Member")
	access, unsubscribe := db.Changes().WatchAccess(m.ID, DefaultRoomID)
	defer unsubscribe()
	neighbour, unsubscribeNeighbour := db.Changes().WatchAccess("neighbour", DefaultRoomID)
	defer unsubscribeNeighbour()
	state, sweep := db.Changes().State(), db.Changes().Admissions()
	if _, err := db.JoinRoom(ctx, m, DefaultRoomID, 1, 99); !errors.Is(err, ErrRoomPasswordChanged) {
		t.Fatal(err)
	}
	for _, ch := range []<-chan struct{}{access, neighbour, state, sweep} {
		select {
		case <-ch:
			t.Fatal("failed transaction published an invalidation")
		default:
		}
	}
	if _, err := db.JoinRoom(ctx, m, DefaultRoomID, 1, 0); err != nil {
		t.Fatal(err)
	}
	for _, ch := range []<-chan struct{}{access, state, sweep} {
		select {
		case <-ch:
		default:
			t.Fatal("committed join missed an observer")
		}
	}
	select {
	case <-neighbour:
		t.Fatal("another member's join woke an unrelated access check")
	default:
	}
	if _, err := db.JoinRoom(ctx, m, DefaultRoomID, 1, 0); err != nil {
		t.Fatal(err)
	}
	select {
	case <-access:
		t.Fatal("idempotent retry woke the media or stream data path")
	default:
	}
	if _, err := db.RevokeAndTrack(ctx, admin, EndRoomCall, DefaultRoomID, ""); err != nil {
		t.Fatal(err)
	}
	for _, ch := range []<-chan struct{}{access, neighbour} {
		select {
		case <-ch:
		default:
			t.Fatal("room-wide change missed an observer")
		}
	}
}
