package telemetry

import (
	"sync"
	"time"
)

const (
	bucketWidth = 5 * time.Second
	bucketCount = 60
)

type Responses struct {
	Total        uint64 `json:"total"`
	ClientErrors uint64 `json:"client_errors"`
	ServerErrors uint64 `json:"server_errors"`
}

type HTTPStats struct {
	InFlight    int          `json:"in_flight"`
	Streams     int          `json:"streams"`
	Interrupted uint64       `json:"interrupted"`
	Totals      Responses    `json:"totals"`
	Latency     LatencyStats `json:"latency"`
	// Oldest first. Only finished intervals since startup are included.
	IntervalSeconds int         `json:"interval_seconds"`
	EndAt           int64       `json:"end_at"`
	History         []Responses `json:"history"`
}

type bucket struct {
	index int64
	Responses
}

// HTTP tracks one application. A separate slot for the current interval
// keeps the previous five minutes readable without a ticker or per-request IDs.
type HTTP struct {
	start             time.Time
	mu                sync.Mutex
	inFlight, streams int
	interrupted       uint64
	totals            Responses
	latency           Latency
	buckets           [bucketCount + 1]bucket
}

func NewHTTP() *HTTP { return &HTTP{start: time.Now()} }

func (h *HTTP) Begin() {
	h.mu.Lock()
	h.inFlight++
	h.mu.Unlock()
}

func (h *HTTP) OpenStream() {
	h.mu.Lock()
	h.inFlight--
	h.streams++
	h.mu.Unlock()
}

func (c *Responses) add(status int) {
	c.Total++
	switch status / 100 {
	case 4:
		c.ClientErrors++
	case 5:
		c.ServerErrors++
	}
}

// End counts the actual response status, if any. A cancelled write can
// overlap a status. Open event streams have their own gauge, not a latency.
func (h *HTTP) End(status int, stream, interrupted bool, elapsed time.Duration) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if stream {
		h.streams--
		return
	}
	h.inFlight--
	if interrupted {
		h.interrupted++
	}
	if status == 0 {
		return
	}
	i := int64(time.Since(h.start) / bucketWidth)
	b := &h.buckets[i%int64(len(h.buckets))]
	if b.index != i {
		*b = bucket{index: i}
	}
	b.add(status)
	h.totals.add(status)
	h.latency.observe(elapsed.Microseconds())
}

func (h *HTTP) Stats() HTTPStats {
	h.mu.Lock()
	defer h.mu.Unlock()
	now := time.Now()
	elapsed := now.Sub(h.start)
	end := int64(elapsed / bucketWidth)
	history := make([]Responses, min(end, bucketCount))
	for pos := range history {
		i := end - int64(len(history)) + int64(pos)
		if b := h.buckets[i%int64(len(h.buckets))]; b.index == i {
			history[pos] = b.Responses
		}
	}
	return HTTPStats{
		InFlight: h.inFlight, Streams: h.streams, Interrupted: h.interrupted,
		Totals: h.totals, Latency: h.latency.Stats(),
		IntervalSeconds: int(bucketWidth / time.Second),
		EndAt:           now.Add(-(elapsed % bucketWidth)).Unix(),
		History:         history,
	}
}
