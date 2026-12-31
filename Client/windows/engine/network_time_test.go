//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"net"
	"testing"
	"time"
)

func fixtureClock() *networkClock {
	c := newNetworkClock()
	now := ticks()
	c.begin(now, time.Now())
	c.finish([]timeSample{{time.Now().UTC(), now, 0}}, now)
	return c
}

func ntpFixture(nonce []byte, sec uint32) []byte {
	b := make([]byte, 48)
	b[0], b[1] = 0x24, 2
	copy(b[24:], nonce)
	for _, i := range []int{32, 40} {
		binary.BigEndian.PutUint32(b[i:], sec+uint32(2208988800))
		binary.BigEndian.PutUint32(b[i+4:], uint32(1)<<31)
	}
	return b
}

func TestNetworkClock(t *testing.T) {
	nonce := []byte("testtime")
	for _, s := range []uint32{1777777777, 2085978496, 2234567890} {
		raw := ntpFixture(nonce, s)
		if value := estimateUTC(raw, nonce, 200*time.Millisecond); !value.Equal(time.Unix(int64(s), 600000000)) {
			t.Fatal("NTP era or RTT error", value)
		}
		for _, edit := range []func([]byte){
			func(b []byte) { b[0] = 0x23 }, func(b []byte) { b[0] = 0xe4 }, func(b []byte) { b[0] = 0x14 },
			func(b []byte) { b[1] = 0 }, func(b []byte) { b[1] = 16 }, func(b []byte) { b[24]++ },
			func(b []byte) { clear(b[32:40]) }, func(b []byte) { clear(b[40:48]) },
			func(b []byte) { b[36] = 0xc0 }, func(b []byte) { b[44] = 0xc0 },
		} {
			copy := bytes.Clone(raw)
			edit(copy)
			if !estimateUTC(copy, nonce, 100*time.Millisecond).IsZero() {
				t.Fatal("accepted invalid time reply")
			}
		}
		if !estimateUTC(raw[:47], nonce, 0).IsZero() || !estimateUTC(raw, nonce, 5*time.Second).IsZero() {
			t.Fatal("bad sample length or delay")
		}
	}
	// A local UDP server copies the random client nonce, exactly like an
	// NTP server. No test ever sends a packet to an external time service.
	srv, err := net.ListenPacket("udp4", "127.0.0.1:0")
	check(t, err)
	defer srv.Close()
	go func() {
		var req [48]byte
		n, peer, e := srv.ReadFrom(req[:])
		if e == nil && n == 48 && req[0] == 0x23 && binary.BigEndian.Uint64(req[40:]) != 0 {
			srv.WriteTo(ntpFixture(req[40:], 2234567890), peer)
		}
	}()
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	sample := measureTime(ctx, srv.LocalAddr().String())
	if sample.utc.IsZero() || sample.utc.Year() != 2040 {
		t.Fatal("NTP probe", sample.utc)
	}
	c := newNetworkClock()
	now := int64(1000)
	wall := time.Unix(1777777777, 0).UTC()
	if c.readAt(now, wall).status != "checking" || !c.begin(now, wall) || c.begin(now+100000, wall) {
		t.Fatal("overlapping query")
	}
	c.finish(nil, now)
	if r := c.readAt(now, wall); r.status != "unavailable" || !r.retry || c.begin(now+59999, wall) {
		t.Fatal("failed query retry", r)
	}
	c.manual()
	if c.begin(now+15999, wall) || !c.begin(now+16000, wall) {
		t.Fatal("manual retry interval")
	}
	now += 16000
	c.finish([]timeSample{{wall.Add(-time.Second), now - 1000, time.Millisecond}, {wall.Add(time.Minute), now, 10 * time.Millisecond}}, now)
	if c.readAt(now, wall.Add(2*time.Second)).status != "ready" || c.readAt(now, wall.Add(-2*time.Second)).status != "ready" || c.readAt(now, wall.Add(2001*time.Millisecond)).status != "offset" {
		t.Fatal("clock tolerance")
	}
	if c.readAt(now, wall.Add(-2350*time.Millisecond)).view()["offsetTenths"] != int64(-24) ||
		c.readAt(now, wall.Add(2120*time.Millisecond)).view()["offsetTenths"] != int64(21) {
		t.Fatal("offset sign or display precision")
	}
	if c.begin(now+599999, wall) || !c.begin(now+600000, wall) {
		t.Fatal("automatic refresh interval")
	}
	c.finish(nil, now+600000)
	// The lower-latency reply was received one second before the other.
	referenceAt := now - 1000
	if c.readAt(referenceAt+899999, wall.Add(899*time.Second)).status != "ready" || c.readAt(referenceAt+900000, wall.Add(899*time.Second)).status != "unavailable" {
		t.Fatal("expired time retained or failed refresh discarded good reference")
	}
	c.finish([]timeSample{{wall.Add(-time.Hour), now, 1}, {wall.Add(time.Hour), now, 2}, {wall, now, 3}}, now)
	if c.readAt(now, wall).status != "ready" {
		t.Fatal("median time selection")
	}
}

func TestClockRetryAfterTimeChange(t *testing.T) {
	t.Parallel()
	const start = int64(1000)
	utc := time.Unix(1777777777, 0).UTC()
	ahead := utc.Add(time.Hour)
	c := newNetworkClock()
	c.begin(start, ahead)
	c.finish([]timeSample{{utc, start, 0}}, start)
	if r := c.readAt(start, ahead); r.status != "offset" || !r.retry {
		t.Fatal("must allow a recheck immediately after detecting skew", r)
	}
	c.manual()
	c.manual()
	if r := c.readAt(start+1501, ahead); r.retry || r.view()["retrySeconds"] != int64(15) || c.begin(start+1501, ahead) {
		t.Fatal("duplicate requests must share one network countdown", r)
	}
	// Correcting the wall clock does not move the monotonic deadline.
	if c.begin(start+2000, utc.Add(2*time.Second)) || c.readAt(start+2000, utc.Add(2*time.Second)).status != "ready" {
		t.Fatal("local correction should pass before the network cooldown ends")
	}
	if c.begin(start+clockManual, ahead) {
		t.Fatal("a completed check must cancel its queued query")
	}
	c.manual()
	if !c.begin(start+clockManual, ahead) || c.readAt(start+clockManual, ahead).retry {
		t.Fatal("manual retry after the interval should start immediately")
	}
	c.manual()
	c.finish(nil, start+clockManual)
	if r := c.readAt(start+clockManual, ahead); !r.retry || r.retrySeconds != 0 || c.begin(start+2*clockManual, ahead) {
		t.Fatal("clicks during a query must not queue another one", r)
	}
}

func TestNetworkTimeGuard(t *testing.T) {
	f := gateway(t)
	a := activeApp(t, f, nil, "North")
	tnl := a.t
	a.clock.finish([]timeSample{{time.Now().UTC().Add(-4 * time.Second), ticks(), 0}}, ticks())
	if _, err := tnl.startDevice(t.Context(), a.v); !errors.Is(err, timeRequired) {
		t.Fatal("candidate time check", err)
	}
	if _, err := a.l.joinDevice(t.Context(), ""); !errors.Is(err, timeRequired) {
		t.Fatal("issuer time check", err)
	}
	if _, _, err := tnl.authenticate(t.Context(), a.l.own, loginCondition{}); !errors.Is(err, timeRequired) {
		t.Fatal("login time check", err)
	}
	a.clock.finish([]timeSample{{time.Now().UTC(), ticks(), 0}}, ticks())
	check(t, tnl.clock.require())
}
