//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"context"
	"errors"
	"testing"
	"time"
)

func TestRoomDiagnostics(t *testing.T) {
	journal := &clientLog{now: time.Now}
	if journal.epoch() != 0 {
		t.Fatal("enabled without consent")
	}
	journal.generation.Store(1)
	ctx, cancel := context.WithCancelCause(t.Context())
	r := admission{ctx: ctx, l: &login{ctx: t.Context(), t: &tunnel{log: journal}}, stop: cancel}
	m := permitTiming{start: continuousTime(), epoch: journal.epoch(), late: 50_000, prepared: 120, reply: 22_000, relocked: 24_000}
	m.first.Store(20_000)
	m.wrote.Store(500)
	m.record(journal, nil, false)
	if len(journal.pending) != 1 {
		t.Fatal("missing timing")
	}
	row := journal.pending[0]
	detail := row.details.(obj)
	if row.op.name != "permitTiming" || len(detail) != 7 || detail["timer_late_us"] != int64(50_000) ||
		detail["wrote_us"] != int64(500) || detail["first_byte_us"] != int64(20_000) {
		t.Fatal(row)
	}
	journal.generation.Store(3) // cleared + re-enabled
	m.record(journal, offline, false)
	if len(journal.pending) != 1 {
		t.Fatal("collected across consent generations")
	}
	for _, epoch := range []uint64{0, 1, 3} {
		r.logEventWait(timedEvent{received: continuousTime() - 500*time.Millisecond, logEpoch: epoch})
	}
	if len(journal.pending) != 2 || journal.pending[1].op.name != "eventWait" {
		t.Fatal("missing long queue wait")
	}
	r.end("events", errors.New("private connection detail"))
	r.end("heartbeat", denied)
	r.logEnd(journal)
	end := journal.pending[2]
	d := end.details.(obj)
	if end.op.name != "ended" || end.code != "CONNECTION_LOST" || len(d) != 1 || d["source"] != "events" {
		t.Fatal("lost or leaked first cause", end)
	}
	journal.generation.Store(5)
	r.logEnd(journal)
	if len(journal.pending) != 3 {
		t.Fatal("recorded a reason from before the log reset")
	}
}
