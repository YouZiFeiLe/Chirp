//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"context"
	"errors"
	"net/http/httptrace"
	"sync/atomic"
	"time"
)

// Keep the winning cancellation cause. A later cancelled heartbeat or
// HTTP stream must never replace the reason that ended the call.
type roomFailure struct {
	source string
	cause  error
	epoch  uint64
}

func (e *roomFailure) Error() string { return e.cause.Error() }
func (e *roomFailure) Unwrap() error { return e.cause }

func (r *admission) end(source string, err error) {
	var epoch uint64
	if r.l != nil && r.l.t != nil {
		epoch = r.l.t.log.epoch()
	}
	r.stop(&roomFailure{source: source, cause: err, epoch: epoch})
}

func (r *admission) logEnd(log *clientLog) {
	g := log.epoch()
	if g == 0 {
		return
	}
	err := context.Cause(r.ctx)
	source := "room"
	var cause *roomFailure
	switch {
	case errors.As(err, &cause):
		if cause.epoch != g {
			return
		}
		source = cause.source
	case errors.Is(err, context.Canceled):
		source = "cancel"
	case r.l.ctx != nil && r.l.ctx.Err() != nil:
		source = "login"
	case errors.Is(err, mediaFailure):
		source = "media"
	}
	row := logEntry{op: logOp{"room", "ended"}, details: obj{"source": source}, outcome: "failed", code: errorCode(err)}
	if errors.Is(err, context.Canceled) {
		row.outcome, row.code = "cancelled", ""
	}
	log.record(g, row)
}

// Absolute clocks and identifying room or peer data never leave this worker.
// Trace callbacks can finish after cancellation, so each attempt owns its
// atomic markers and the journal receives only a snapshot of the numbers.
type permitTiming struct {
	epoch                                          uint64
	start                                          time.Duration
	late, wait, prepared, reply, relocked, oldLeft int64
	wrote, first                                   atomic.Int64
}

func (m *permitTiming) elapsed() int64 {
	return max(1, (continuousTime() - m.start).Microseconds())
}
func (m *permitTiming) trace(ctx context.Context) context.Context {
	if m == nil {
		return ctx
	}
	m.prepared = m.elapsed()
	return httptrace.WithClientTrace(ctx, &httptrace.ClientTrace{
		WroteRequest: func(info httptrace.WroteRequestInfo) {
			if info.Err == nil {
				m.wrote.Store(m.elapsed())
			}
		},
		GotFirstResponseByte: func() { m.first.Store(m.elapsed()) },
	})
}

func (m *permitTiming) record(log *clientLog, err error, retired bool) {
	if m == nil {
		return
	}
	total := m.elapsed()
	if err == nil && !retired && total < 250_000 && m.late < 50_000 && m.wait < 50_000 &&
		(m.oldLeft == 0 || m.oldLeft-total > 300_000) {
		return
	}
	details := obj{"timer_late_us": m.late, "gate_wait_us": m.wait}
	for key, n := range map[string]int64{
		"old_left_us": m.oldLeft, "prepared_us": m.prepared, "wrote_us": m.wrote.Load(),
		"first_byte_us": m.first.Load(), "reply_us": m.reply, "relocked_us": m.relocked,
	} {
		if n > 0 {
			details[key] = n
		}
	}
	row := logEntry{op: logOp{"room", "permitTiming"}, duration: &total, outcome: "succeeded", details: details}
	if retired {
		row.outcome = "cancelled"
	} else if err != nil {
		row.outcome, row.code = "failed", errorCode(err)
	}
	log.record(m.epoch, row)
}

func (r *admission) logEventWait(item timedEvent) {
	if item.logEpoch == 0 {
		return
	}
	if us := (continuousTime() - item.received).Microseconds(); us >= 100_000 {
		r.l.t.log.record(item.logEpoch, logEntry{op: logOp{"room", "eventWait"}, duration: &us, details: obj{"queued": len(r.events)}})
	}
}
