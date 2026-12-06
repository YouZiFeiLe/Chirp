// Package telemetry keeps bounded, process-local counters without request identifiers.
package telemetry

import (
	"slices"
	"sync"
	"time"
)

// Latency retains only the last 256 completed calls, including failed attempts.
type Latency struct {
	mu     sync.Mutex
	count  uint64
	recent [256]int64
}

type LatencyStats struct {
	Count   uint64 `json:"count"`
	Samples int    `json:"samples"`
	P95US   int64  `json:"p95_us"`
	P99US   int64  `json:"p99_us"`
}

func (l *Latency) ObserveSince(start time.Time) { l.observe(time.Since(start).Microseconds()) }

func (l *Latency) observe(us int64) {
	l.mu.Lock()
	defer l.mu.Unlock()
	l.recent[l.count%uint64(len(l.recent))] = us
	l.count++
}

func (l *Latency) Stats() LatencyStats {
	l.mu.Lock()
	count := l.count
	v := slices.Clone(l.recent[:min(count, uint64(len(l.recent)))])
	l.mu.Unlock()
	if len(v) == 0 {
		return LatencyStats{}
	}
	slices.Sort(v)
	return LatencyStats{Count: count, Samples: len(v), P95US: v[(len(v)*95-1)/100], P99US: v[(len(v)*99-1)/100]}
}
