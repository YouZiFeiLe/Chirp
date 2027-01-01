//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"testing"
	"testing/synctest"
	"time"
)

func TestFileRateFollowsRoom(t *testing.T) {
	const start = 10 * time.Second
	p := &permitLoop{inFlight: true}
	p.begin(start)
	r := &admission{renewals: p, grant: 13000}
	for _, tc := range []struct {
		name string
		age  time.Duration
		want int64
	}{
		{"healthy", 249 * time.Millisecond, fastFileRate},
		{"protect upstream", 250 * time.Millisecond, congestedFileRate},
		{"pause", time.Second, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := r.fileRate(start + tc.age); got != tc.want {
				t.Errorf("rate=%d", got)
			}
		})
	}
	p.inFlight = false
	if r.fileRate(start+2*time.Second) != 0 || r.fileRate(start+1999*time.Millisecond) != fastFileRate {
		t.Fatal("shortened grant must leave room for a renewal even before it starts")
	}
	r.grant = 14000
	r.traffic.permitResult(start+time.Second, time.Second, nil, true)
	r.traffic.congested(start, true)
	if r.traffic.severeUntil != start+3*time.Second {
		t.Fatal("older heartbeat result shortened the pause")
	}
	for range 4 {
		r.traffic.permitResult(start+1500*time.Millisecond, 50*time.Millisecond, nil, false)
	}
	if r.fileRate(start+2*time.Second) != 0 {
		t.Fatal("new burst after stall")
	}
	for n := 1; n <= 3; n++ {
		now := start + time.Duration(2+n)*time.Second
		r.grant = now.Milliseconds() + 3000
		r.traffic.permitResult(now, 50*time.Millisecond, nil, true)
		rate := r.fileRate(now)
		if n < 3 && rate != congestedFileRate || n == 3 && rate != fastFileRate {
			t.Fatal("unexpected recovery", n, rate)
		}
	}
	r.traffic.congested(start+6*time.Second, false)
	if r.fileRate(start+6*time.Second) != congestedFileRate {
		t.Fatal("ignored slow heartbeat")
	}
}

func TestFileRateFollowsMedia(t *testing.T) {
	m := rtc{measured: 1000, rtt: metric(250)}
	if m.localFileRate(1000) != reducedFileRate || m.localFileRate(4000) != fastFileRate {
		t.Fatal("media RTT not time bounded")
	}
	m.localQuality = "POOR"
	if m.localFileRate(5000) != reducedFileRate {
		t.Fatal("ignored poor local quality")
	}
	m.localQuality = "LOST"
	if m.localFileRate(5000) != 0 {
		t.Fatal("file traffic during local loss")
	}
	for _, tc := range []struct {
		name     string
		at       int64
		received uint32
		lost     int32
		want     int64
	}{
		{"one isolated gap", 2000, 1019, 51, fastFileRate},
		{"small sample", 2000, 1008, 52, fastFileRate},
		{"below threshold", 2000, 1048, 52, fastFileRate},
		{"exactly five percent", 2000, 1038, 52, congestedFileRate},
		{"stale sample", 4000, 1038, 52, fastFileRate},
		{"counter reset", 2000, 15, 60, fastFileRate},
		{"out of order", 2000, 1050, 48, fastFileRate},
		{"duplicates", 2000, 1050, -1, fastFileRate},
		{"clock reset", 990, 1020, 54, fastFileRate},
	} {
		t.Run(tc.name, func(t *testing.T) {
			a := reception{group: "A"}
			a.sampleLoss(1000, 1000, 50)
			if a.remoteFileRate(1000) != fastFileRate {
				t.Fatal("first cumulative value treated as recent loss")
			}
			a.sampleLoss(tc.at, tc.received, tc.lost)
			if a.remoteFileRate(tc.at) != tc.want || a.remoteFileRate(tc.at+receptionWindow) != fastFileRate {
				t.Fatal("incorrect rate or stale loss")
			}
			a.reset("B")
			if a.lossAt != 0 || a.received != 0 || a.loss != nil {
				t.Fatal("carried pressure to another track or group")
			}
		})
	}
	a := reception{group: "A", measured: 1000, jitter: metric(40)}
	if a.remoteFileRate(1200) != reducedFileRate || a.remoteFileRate(4000) != fastFileRate {
		t.Fatal("jitter not time bounded")
	}
}

func TestUploadSlices(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		data := bytes.Repeat([]byte{0x31}, 1024*1024)
		slow := func() int64 { return congestedFileRate }
		body := newUploadBody(t.Context(), data, slow)
		defer body.Close()
		start := time.Now()
		b := make([]byte, len(data))
		n, err := body.Read(b)
		check(t, err)
		if n != 32<<10 {
			t.Fatal("unbounded first write", n)
		}
		_, err = io.ReadFull(body, b[n:])
		check(t, err)
		if !bytes.Equal(b, data) || time.Since(start) != 31*125*time.Millisecond {
			t.Fatal("changed bytes or rate", time.Since(start))
		}
		if _, err = body.Read(b); err != io.EOF {
			t.Fatal("missing EOF")
		}
		cut := newUploadBody(t.Context(), data, slow)
		cut.next = time.Now().Add(time.Second)
		finished := make(chan error, 1)
		go func() {
			_, err := cut.Read(b)
			finished <- err
		}()
		synctest.Wait()
		before := time.Now()
		check(t, cut.Close())
		clear(data) // The owner may immediately reuse its chunk buffer.
		if err := <-finished; !errors.Is(err, context.Canceled) || !time.Now().Equal(before) {
			t.Fatal("close did not interrupt a paced read", err)
		}
		check(t, cut.Close())
		if n, err := cut.Read(b); n != 0 || !errors.Is(err, io.ErrClosedPipe) {
			t.Fatal("read after body close", n, err)
		}
	})
}

func TestUploadYieldsDuringStall(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		start := time.Now()
		data := bytes.Repeat([]byte{0x53}, 96<<10)
		body := newUploadBody(t.Context(), data, func() int64 {
			elapsed := time.Since(start)
			if elapsed == 0 || elapsed >= 2*time.Second && elapsed < 3*time.Second {
				return congestedFileRate
			}
			return 0
		})
		defer body.Close()
		buf := make([]byte, len(data))
		n, err := body.Read(buf)
		check(t, err)
		m, err := body.Read(buf[n:])
		check(t, err)
		if n+m != 64<<10 || !bytes.Equal(data[:n+m], buf[:n+m]) || time.Since(start) < 2*time.Second {
			t.Fatal("data supplied during pause or incorrect resume")
		}
		time.Sleep(time.Second)
		before := time.Now()
		k, err := body.Read(buf[n+m:])
		if k != 0 || !errors.Is(err, offline) || time.Since(before) != 8*time.Second {
			t.Fatal("ticket not abandoned on prolonged pause", k, err, time.Since(before))
		}
	})
}
