package room

import (
	"context"
	"errors"
	"log/slog"
	"maps"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testclient"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testdb"
)

type directoryMedia struct {
	calls, discoveries atomic.Int32
	lists              map[string][]Participant
	unavailable        string
}

func (m *directoryMedia) ListRooms(context.Context) ([]string, error) {
	m.discoveries.Add(1)
	ids := slices.Collect(maps.Keys(m.lists))
	if m.unavailable != "" {
		ids = append(ids, m.unavailable)
	}
	return ids, nil
}

func (m *directoryMedia) Participants(_ context.Context, id string) ([]Participant, error) {
	m.calls.Add(1)
	if id == m.unavailable {
		return nil, errors.New("offline")
	}
	return m.lists[id], nil
}

func TestRefreshStatsDistinguishCachedPartialAndFullReads(t *testing.T) {
	media := &directoryMedia{unavailable: "friends"}
	d := NewDirectory(media, nil, slog.Default())
	configs := []store.RoomConfig{{RoomID: "friends"}}
	d.mediaSnapshot(t.Context(), configs)
	d.mediaSnapshot(t.Context(), configs)
	failed := d.RefreshStats()
	if failed.Failures != 1 || failed.LastFailureAt == 0 || failed.LastFullSuccessAt != 0 || media.discoveries.Load() != 1 {
		t.Fatal(failed)
	}
	media.unavailable = ""
	d.Invalidate("friends")
	d.mediaSnapshot(t.Context(), configs)
	if got := d.RefreshStats(); got != failed {
		t.Fatal("partial refresh changed full success", got)
	}
	d.mediaSnapshot(t.Context(), append(configs, store.RoomConfig{RoomID: "other"}))
	if got := d.RefreshStats(); got.LastFullSuccessAt == 0 || got.Failures != 1 || got.LastFailureAt != failed.LastFailureAt {
		t.Fatal(got)
	}
}

func TestDirectoryIncludesDevicesStillVerifying(t *testing.T) {
	ctx := context.Background()
	dsn := testdb.Path(t)
	db, err := store.Open(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	testdb.SeedRooms(t, dsn)
	join := func(name, roomID string) Participant {
		t.Helper()
		member, _, err := testclient.AddMember(ctx, db, name)
		if err != nil {
			t.Fatal(err)
		}
		entry, err := db.JoinRoom(ctx, member, roomID, 1, 0)
		if err != nil {
			t.Fatal(err)
		}
		return Participant{ID: entry.Identity(), DisplayName: name}
	}
	a, b, c := join("Alice", "friends"), join("Bob", "friends"), join("Cora", "friends")
	other := join("Dan", "room-2")
	live := []string{c.ID, a.ID, b.ID, other.ID, "unknown"}
	media := &directoryMedia{lists: map[string][]Participant{"room-2": {other}}}
	groupIdentities := func(roomID string) []string {
		if roomID == "friends" {
			return live
		}
		return nil
	}
	directory := NewDirectory(media, groupIdentities, slog.Default())
	check := func(want ...Participant) {
		t.Helper()
		rooms, err := directory.Rooms(ctx, db, "protocol")
		if err != nil {
			t.Fatal(err)
		}
		slices.SortFunc(want, func(x, y Participant) int { return strings.Compare(x.ID, y.ID) })
		if !slices.Equal(rooms[0].Participants, want) || !slices.Equal(rooms[1].Participants, []Participant{other}) {
			t.Fatalf("unexpected directory: friends=%v, room-2=%v", rooms[0].Participants, rooms[1].Participants)
		}
	}
	check(a, b, c)
	media.lists["friends"] = []Participant{a}
	directory = NewDirectory(media, groupIdentities, slog.Default())
	check(a, b, c)
	// Signaling-only presence changes even while the SFU snapshot is cached.
	live = []string{b.ID}
	check(a, b)
}

func TestDirectoryCoalescesAndFiltersStaleRoomEntries(t *testing.T) {
	ctx := context.Background()
	dsn := testdb.Path(t)
	db, err := store.Open(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	testdb.SeedRooms(t, dsn)
	member, _, err := testclient.AddMember(ctx, db, "Latest name")
	if err != nil {
		t.Fatal(err)
	}
	old, err := db.JoinRoom(ctx, member, "friends", 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	current, err := db.JoinRoom(ctx, member, "room-2", 2, 0)
	if err != nil {
		t.Fatal(err)
	}
	media := &directoryMedia{lists: map[string][]Participant{"friends": {{ID: old.Identity(), DisplayName: "stale"}}, "room-2": {{ID: current.Identity(), DisplayName: "Old nickname"}}}, unavailable: "room-4"}
	directory := NewDirectory(media, nil, slog.Default())
	var wg sync.WaitGroup
	for range 10 {
		wg.Go(func() {
			rooms, err := directory.Rooms(ctx, db, "protocol")
			if err != nil {
				t.Error(err)
				return
			}
			if len(rooms) != 5 || len(rooms[0].Participants) != 0 || len(rooms[1].Participants) != 1 || rooms[1].Participants[0].DisplayName != "Latest name" || rooms[3].Participants != nil || rooms[3].MediaStatus != "unavailable" {
				t.Error("directory leaked stale entries or hid failure", rooms)
			}
		})
	}
	wg.Wait()
	if media.calls.Load() != 3 || media.discoveries.Load() != 1 {
		t.Fatal("expected one discovery and three open rooms", media.calls.Load())
	}
	media.lists["room-2"] = nil
	directory.Invalidate("room-2")
	directory.Invalidate("room-2")
	updated, err := directory.Rooms(ctx, db, "protocol")
	if err != nil || len(updated[1].Participants) != 0 || media.calls.Load() != 4 || media.discoveries.Load() != 1 {
		t.Fatal("duplicate hints did not refresh just the affected room", err)
	}
	// A missed notification is repaired by the next full reconciliation.
	media.lists["room-2"] = []Participant{{ID: current.Identity()}}
	directory.fetched = time.Time{}
	updated, err = directory.Rooms(ctx, db, "protocol")
	if err != nil || len(updated[1].Participants) != 1 || media.discoveries.Load() != 2 {
		t.Fatal("full refresh missed a participant", err)
	}
	if err := db.LeaveRoom(ctx, member, "room-2", current.EntryID); err != nil {
		t.Fatal(err)
	}
	rooms, err := directory.Rooms(ctx, db, "protocol")
	if err != nil || len(rooms[1].Participants) != 0 {
		t.Fatal("cached SFU state retained revoked admission", err)
	}
}

type changingDirectoryMedia struct {
	entered, release chan struct{}
	calls            atomic.Int32
}

func (*changingDirectoryMedia) ListRooms(context.Context) ([]string, error) {
	return []string{"friends"}, nil
}
func (m *changingDirectoryMedia) Participants(ctx context.Context, id string) ([]Participant, error) {
	if m.calls.Add(1) == 1 {
		close(m.entered)
		select {
		case <-m.release:
			return nil, nil
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	return []Participant{{ID: "new arrival"}}, nil
}

func TestDirectoryKeepsInvalidationRacingARefresh(t *testing.T) {
	media := &changingDirectoryMedia{entered: make(chan struct{}), release: make(chan struct{})}
	directory := NewDirectory(media, nil, slog.Default())
	configs := []store.RoomConfig{{RoomID: "friends"}}
	finished := make(chan struct{})
	go func() {
		directory.mediaSnapshot(t.Context(), configs)
		close(finished)
	}()
	<-media.entered
	directory.Invalidate("friends")
	close(media.release)
	<-finished
	roster := directory.mediaSnapshot(t.Context(), configs)["friends"]
	if len(roster) != 1 || roster[0].ID != "new arrival" || media.calls.Load() != 2 {
		t.Fatal("a refresh overwrote a newer invalidation", roster)
	}
}
