//go:build windows && amd64 && integration

package main

import (
	"context"
	"errors"
	"math/rand/v2"
	"net"
	"os"
	"strconv"
	"sync"
	"testing"
	"time"
)

// Here the bottleneck is at the receiving TCP socket. The gateway can
// continue writing into its normal TCP buffers between reads. Keep the
// downloads running across a real rotation, including a muted interval.
func TestWindowsSaturatedRotation(t *testing.T) {
	f := gateway(t)
	var up, down linkStall
	f.wrap = func(c net.Conn) net.Conn { return &stalledSocket{c, t.Context(), &up, &down} }
	a, _ := f.register(t, "Swan", nil)
	a.watch(func(string, any) {})
	x := enterTest(t, a)
	initial := x.liveRound(t, 1)
	check(t, x.intent(initial, "mute", false))
	start := ticks()
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan struct{})
	go func() {
		defer close(done)
		runDownloads(t, ctx, &down, 2304<<10, 16<<10, 250*time.Millisecond)
	}()
	defer func() { cancel(); <-done }()

	current, muted := initial, false
	toggles := []int64{9000, 11500, 35500, 38000, 55000, 68000}
	var grants, frames, changes int
	var previous, switched int64
	authStart := a.auth.Load().until
	timer := time.NewTicker(100 * time.Millisecond)
	defer timer.Stop()
	for {
		select {
		case <-x.ctx.Done():
			t.Fatal("call ended during downloads", ticks()-start, context.Cause(x.ctx))
		case <-timer.C:
			age := ticks() - start
			x.gate.Lock()
			ready, want, grant := x.allowed(), x.wantMic, x.grant
			if ready && current != x.live.name {
				current, switched = x.live.name, age
			}
			x.gate.Unlock()
			if want == muted {
				t.Fatal("lost microphone choice", age)
			}
			if ready && grant != previous {
				grants++
				previous = grant
			}
			if ready && changes < len(toggles) && age >= toggles[changes] {
				muted = !muted
				check(t, x.intent(current, "mute", muted))
				changes++
			}
			if x.sealVoice(current, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
				if muted {
					t.Fatal("handed off muted voice during downloads", age)
				}
				frames++
			}
		case <-done:
			advanced := a.auth.Load().until - authStart
			t.Logf("downloads %d ms, switch %d ms, directory advanced %d ms, grants %d, frames %d, toggles %d",
				ticks()-start, switched, advanced, grants, frames, changes)
			if current == initial || changes != len(toggles) || advanced < 30000 || grants < 36 || frames < 400 || muted {
				t.Fatal("missing rotation, authorization or audio progress")
			}
			x.wait(t, func(obj) bool {
				x.gate.Lock()
				defer x.gate.Unlock()
				return x.allowed() && x.live.name == current && x.mic && x.fileRate(continuousTime()) == fastFileRate
			})
			return
		}
	}
}

// Keep the real directory monitor, one admission and the production server
// rotation clock. The lab runs a clean call and one with recurring asymmetric
// queueing. There is no microphone, speaker or public network dependency.
func TestWindowsSoloSoak(t *testing.T) {
	raw := os.Getenv("CHIRP_TEST_SOLO_MINUTES")
	if raw == "" {
		t.Skip("opt in with Test-WeakNetwork.ps1 -SoloMinutes")
	}
	minutes, err := strconv.Atoi(raw)
	if err != nil || minutes < 1 || minutes > 180 {
		t.Fatal("invalid solo duration")
	}
	for _, mode := range []string{"clean", "congested"} {
		t.Run(mode, func(t *testing.T) {
			t.Parallel()
			f := gateway(t)
			var up, down linkStall
			f.wrap = func(c net.Conn) net.Conn { return &stalledSocket{c, t.Context(), &up, &down} }
			a, _ := f.register(t, "Beach", nil)
			a.watch(func(string, any) {})
			x := enterTest(t, a)
			name := x.liveRound(t, 1)
			check(t, x.intent(name, "mute", false))
			muted := false
			// Exercise a slow direction, both directions and the region
			// around a natural switch. Never shift a permission deadline.
			bursts := []struct{ at, up, down int64 }{
				{14600, 1200, 0}, {29500, 0, 1850}, {44700, 1400, 1400}, {59600, 600, 600},
			}
			start := ticks()
			previous := int64(0)
			var grants, rotations, changes, injected, sealed int
			timer := time.NewTicker(100 * time.Millisecond)
			defer timer.Stop()
			for {
				select {
				case <-x.ctx.Done():
					t.Fatalf("room ended after %d ms, %d switches: %v", ticks()-start, rotations, context.Cause(x.ctx))
				case <-timer.C:
				}
				elapsed := ticks() - start
				if mode == "congested" && injected < minutes*len(bursts) {
					b := bursts[injected%len(bursts)]
					if elapsed >= int64(injected/len(bursts))*60000+b.at {
						now := continuousTime()
						up.until.Store(int64(now + time.Duration(b.up)*time.Millisecond))
						down.until.Store(int64(now + time.Duration(b.down)*time.Millisecond))
						injected++
					}
				}
				x.mu.Lock()
				x.snapshots = nil // avoid retaining a long test's historical views
				x.mu.Unlock()
				x.gate.Lock()
				ready, want, grant := x.allowed(), x.wantMic, x.grant
				current := ""
				if ready {
					current = x.live.name
				}
				x.gate.Unlock()
				if want == muted {
					t.Fatal("lost microphone choice", elapsed)
				}
				if ready {
					if current != name {
						rotations++
						name = current
						t.Logf("rotation %d after %d ms, %d observed grants, muted=%v", rotations, elapsed, grants, muted)
					}
					if grant != previous {
						previous = grant
						grants++
					}
					if changes < minutes && elapsed >= int64(changes)*60000+20000 {
						muted = !muted
						check(t, x.intent(name, "mute", muted))
						changes++
					}
				}
				if x.sealVoice(name, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
					if muted {
						t.Fatal("muted audio handed off", elapsed)
					}
					sealed++
				}
				if elapsed >= int64(minutes)*60000+7000 {
					break
				}
			}
			if rotations < max(1, minutes-1) || changes != minutes || grants < minutes*60 || sealed < 100 {
				t.Fatal("call did not progress", rotations, changes, grants, sealed)
			}
			if mode == "congested" && (injected != minutes*len(bursts) || up.hits.Load() < int32(minutes) || down.hits.Load() < int32(minutes)) {
				t.Fatal("insufficient competition", injected, up.hits.Load(), down.hits.Load())
			}
			if x.ctx.Err() != nil {
				t.Fatal("ended before explicit leave", context.Cause(x.ctx))
			}
			check(t, x.leave(t.Context()))
			t.Logf("minutes=%d rotations=%d grants=%d microphone changes=%d synthetic frames=%d bursts=%d blocked writes=%d reads=%d",
				minutes, rotations, grants, changes, sealed, injected, up.hits.Load(), down.hits.Load())
		})
	}
}

// Independently fill the logical queues on the two directions of a real
// tunnel. A seeded series of short interruptions changes on its own clock,
// without coordinating it with the client's permit or heartbeat phase.
func TestWindowsChangingPath(t *testing.T) {
	for seed := 1; seed <= 8; seed++ {
		t.Run("seed"+strconv.Itoa(seed), func(t *testing.T) {
			testChangingPath(t, uint64(seed))
		})
	}
}

func testChangingPath(t *testing.T, seed uint64) {
	f := gateway(t)
	var up, down linkStall
	f.wrap = func(c net.Conn) net.Conn { return &stalledSocket{c, t.Context(), &up, &down} }
	l, _ := f.register(t, "Harbour", nil)
	traceFailedPermits(t, l)
	l.watch(func(string, any) {})
	x := enterTest(t, l)
	group := x.liveRound(t, 1)
	check(t, x.intent(group, "mute", false))
	directory := l.auth.Load()
	ctx, cancel := context.WithCancel(t.Context())
	var workers sync.WaitGroup
	defer func() { cancel(); workers.Wait() }()
	// HTTP bodies supply competing bytes only. The second set shares
	// the client's outgoing queue (a backup or an upload in another app).
	workers.Go(func() { runDownloads(t, ctx, &down, 1024<<10, 4<<10, 75*time.Millisecond) })
	workers.Go(func() {
		if waitFor(ctx, 4*time.Second) == nil {
			runDownloads(t, ctx, &up, 768<<10, 4<<10, 75*time.Millisecond)
		}
	})
	src := rand.New(rand.NewPCG(20270101, seed))
	var grants, limited, paused int
	var previous int64
	start := ticks()
	minimum := int64(3000)
	next := continuousTime()
	for range 34 {
		// Vary the length and direction of each stall. Let both queues
		// drain completely before checking final progress and recovery.
		now := next
		tx, rx := src.IntN(701)+100, src.IntN(701)+100
		switch src.IntN(3) {
		case 0:
			tx = 0
		case 1:
			rx = 0
		}
		up.until.Store(int64(now + time.Duration(tx)*time.Millisecond))
		down.until.Store(int64(now + time.Duration(rx)*time.Millisecond))
		next += time.Duration(src.IntN(301)+850) * time.Millisecond
		for continuousTime() < next {
			if waitFor(x.ctx, min(100*time.Millisecond, next-continuousTime())) != nil {
				t.Fatal("lost call", ticks()-start, context.Cause(x.ctx))
			}
			x.gate.Lock()
			ready := x.allowed() && x.live.name == group && x.mic
			grant, rate := x.grant, x.fileRate(continuousTime())
			x.gate.Unlock()
			if !ready || !x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
				t.Fatal("lost original sender", ticks()-start, context.Cause(x.ctx))
			}
			if grant != previous {
				previous, grants = grant, grants+1
			}
			minimum = min(minimum, grant-ticks())
			if rate == 0 {
				paused++
			} else if rate <= congestedFileRate {
				limited++
			}
		}
	}
	workers.Wait()
	x.wait(t, func(obj) bool {
		x.gate.Lock()
		defer x.gate.Unlock()
		return x.allowed() && x.mic && x.live.name == group && x.fileRate(continuousTime()) == fastFileRate
	})
	t.Logf("%d ms, blocked writes %d reads %d, grants %d, least sampled grant left %d ms, limited %d paused %d",
		ticks()-start, up.hits.Load(), down.hits.Load(), grants, minimum, limited, paused)
	if up.hits.Load() < 3 || down.hits.Load() < 3 || grants < 20 || limited == 0 || paused == 0 || l.auth.Load() == directory {
		t.Fatal("missing competition, adaptation or renewal")
	}
}

// A measurement, separate from the strict 12 s call-retention test. Each
// gateway write waits behind four downloads for twice as long. Keep the
// load running after a deadline to exercise rejection of delayed responses.
func TestWindowsBacklogBoundary(t *testing.T) {
	link := &busyListener{ctx: t.Context()}
	f := gatewayWithListener(t, func(inner net.Listener) net.Listener {
		link.Listener = inner
		return link
	})
	l, _ := f.register(t, "Solo", nil)
	l.watch(func(string, any) {})
	x := enterTest(t, l)
	group := x.liveRound(t, 1)
	check(t, x.intent(group, "mute", false))
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan struct{})
	start := ticks()
	go func() {
		defer close(done)
		runDownloads(t, ctx, &link.download, 768<<10, 16<<10, 250*time.Millisecond)
	}()
	defer func() { cancel(); <-done }()
	timer := time.NewTicker(50 * time.Millisecond)
	defer timer.Stop()
	var grants int
	var latest int64
	for {
		select {
		case <-timer.C:
			x.gate.Lock()
			if x.grant > latest {
				grants++
				latest = x.grant
			}
			x.gate.Unlock()
		case <-x.ctx.Done():
			elapsed := ticks() - start
			if !errors.Is(context.Cause(x.ctx), failure("GROUP_LEASE_EXPIRED")) || latest == 0 || ticks() < latest {
				t.Fatal("unexpected stop", elapsed, context.Cause(x.ctx))
			}
			assertStopped := func() {
				t.Helper()
				if x.viewData()["ready"] == true || x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) || x.intent(group, "mute", false) == nil {
					t.Fatal("expired sender usable")
				}
			}
			assertStopped()
			<-done
			check(t, waitFor(ctx, time.Second))
			assertStopped()
			t.Logf("retained=false, expired after %d ms, grants %d, late responses rejected", elapsed, grants)
			return
		case <-done:
			x.wait(t, func(obj) bool {
				x.gate.Lock()
				defer x.gate.Unlock()
				return x.allowed() && x.mic && x.live.name == group && x.fileRate(continuousTime()) == fastFileRate
			})
			if grants < 8 || !x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
				t.Fatal("no sender progress")
			}
			t.Logf("retained=true, grants %d", grants)
			return
		}
	}
}
