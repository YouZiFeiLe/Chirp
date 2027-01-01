//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"context"
	"sync/atomic"
	"testing"
	"time"
)

func TestMicrophoneSwitchFailure(t *testing.T) {
	ctx := t.Context()
	f := gateway(t)
	a, _ := f.register(t, "Alpine", nil)
	create, err := a.prepare(ctx, "room/create", obj{"name": "Coast"})
	check(t, err)
	check(t, a.commit(ctx, create))
	panel, err := a.admin(ctx)
	check(t, err)
	var target string
	for _, row := range panel["rooms"].([]obj) {
		if row["name"] == "Coast" {
			target = row["room"].(string)
		}
	}
	var fail, switching atomic.Bool
	var reserved atomic.Int32
	before := func(ctx context.Context, path string, _ []byte) (int, []byte) {
		if !switching.Load() {
			return 0, nil
		}
		switch path {
		case "/room/preflight":
			if fail.Load() {
				return 403, pack("DENIED")
			}
		case "/room/leave":
			<-ctx.Done()
			return 503, pack("BUSY")
		case "/room/reserve":
			reserved.Add(1)
		}
		return 0, nil
	}
	relayRoom(t, a, before, nil)
	a.watch(func(string, any) {})
	t.Cleanup(func() { a.cancel(context.Canceled); a.wg.Wait() })
	x := enterTest(t, a)
	group := x.liveRound(t, 1)
	app := sasClient(t, x).app
	check(t, x.intent(group, "mute", false))
	switching.Store(true)
	plan := previewRoom(t, app, target, x.entry)
	fail.Store(true)
	_, err = app.enter(ctx, plan)
	if errorCode(err) != "DENIED" || app.room.Load() != x.admission {
		t.Fatal("failed recheck lost the original call", err)
	}
	send := func() bool { return x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) }
	if !send() {
		t.Fatal("recheck muted the original room")
	}
	fail.Store(false)
	plan = previewRoom(t, app, target, x.entry)
	start := time.Now()
	_, err = app.enter(ctx, plan)
	if errorCode(err) != "ROOM_RELEASE_UNCONFIRMED" || app.room.Load() != nil {
		t.Fatal("unconfirmed switch published a room", err)
	}
	if reserved.Load() != 0 || send() {
		t.Fatal("reserved the target or sent after losing the original place")
	}
	t.Logf("release timeout %v, zero target reservations, old sender stopped", time.Since(start))
}

func TestRejoinAfterLostRelease(t *testing.T) {
	f := gateway(t)
	l, _ := f.register(t, "Bay", nil)
	var phase, reserves, leaves atomic.Int32
	var old string
	relayRoom(t, l, func(_ context.Context, path string, body []byte) (int, []byte) {
		mode := phase.Load()
		if mode == 0 {
			return 0, nil
		}
		switch path {
		case "/room/leave":
			leaves.Add(1)
			if !bytes.Equal(body, pack(obj{"room": "friends", "entry_id": old})) {
				t.Error("attempted to release a different entry")
			}
			if mode == 2 {
				return 200, pack(obj{"entry_id": hx(id()), "released": "absent"})
			}
		case "/room/preflight":
			if mode == 2 {
				t.Error("preflight before release confirmation")
			}
		case "/room/reserve":
			reserves.Add(1)
			if mode == 3 {
				return 200, pack(old)
			}
		}
		return 0, nil
	}, func(_ context.Context, path string, _ []byte) (int, []byte) {
		if phase.Load() == 1 && path == "/room/leave" {
			// Removal succeeded, but neither reply made it back intact.
			return 503, pack("BUSY")
		}
		return 0, nil
	})
	x := enterTest(t, l)
	x.liveRound(t, 1)
	app := sasClient(t, x).app
	app.media = func() roomMedia { return nil }
	app.cache = t.TempDir()
	old = x.entry
	phase.Store(1)
	if err := app.leave(t.Context()); err == nil || !l.lastExit.pending || l.active.Load() != nil {
		t.Fatal("missing receipt treated as success or kept old admission live")
	}
	phase.Store(2)
	var name string
	for _, room := range l.lobby.Load().Rooms {
		if room.RoomID == "friends" {
			name = room.DisplayName
		}
	}
	_, err := app.preflight(t.Context(), arguments{Room: "friends", Name: name, Attempt: hx(id()[:16])})
	if errorCode(err) != "ROOM_RELEASE_UNCONFIRMED" || app.plan != nil || reserves.Load() != 0 {
		t.Fatal("accepted a foreign leave receipt", err)
	}
	phase.Store(3)
	plan := previewRoom(t, app, "friends", "")
	if l.lastExit.pending {
		t.Fatal("did not accept the original entry's absent receipt")
	}
	if _, err = app.enter(t.Context(), plan); errorCode(err) != "ROOM_RELEASE_UNCONFIRMED" || app.room.Load() != nil {
		t.Fatal("reused a retired admission", err)
	}
	phase.Store(4)
	plan = previewRoom(t, app, "friends", "")
	result, err := app.enter(t.Context(), plan)
	check(t, err)
	phase.Store(0)
	defer app.leave(t.Context())
	if result.(obj)["entry"] == old || l.lastExit.pending || reserves.Load() != 2 || leaves.Load() != 5 {
		t.Fatal("not exactly one new entry", reserves.Load(), leaves.Load())
	}
}
