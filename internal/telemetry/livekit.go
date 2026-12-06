package telemetry

import (
	"context"
	"log/slog"
	"math"
	"sync"
	"time"
)

const mediaStep = 15 // seconds
const mediaHour = 3600 / mediaStep

// LiveKit collects independently of dashboard requests. A slot contains the
// delta ending at its tick and signed events received during the tick.
type mediaSlot struct {
	tick    int64
	covered int64
	data    mediaBatch
	events  mediaEvents
}

type LiveKit struct {
	url              string
	mu               sync.Mutex
	history          [mediaHour + 2]mediaSlot
	events           eventTracker
	previous         *mediaSource
	attempt, success int64
	status           string
	cached           *LiveKitStats
	cachedTick       int64
}

func NewLiveKit(url string) *LiveKit {
	return &LiveKit{url: url, status: "starting", events: eventTracker{
		seen: make(map[[32]byte]int64), recent: make(map[[32]byte]recentEvent),
	}}
}

func (m *LiveKit) slot(tick int64) *mediaSlot {
	s := &m.history[tick%int64(len(m.history))]
	if s.tick != tick {
		*s = mediaSlot{tick: tick}
	}
	return s
}

func (m *LiveKit) Monitor(ctx context.Context, logger *slog.Logger) {
	if m == nil || m.url == "" {
		return
	}
	lastError := ""
	for {
		now := time.Now()
		src, problem := scrapeMedia(ctx, m.url)
		if ctx.Err() != nil {
			return
		}
		m.record(now.Unix(), src, problem)
		if problem != lastError {
			if problem != "" {
				logger.WarnContext(ctx, "LiveKit metrics unavailable", "event", "media.metrics_failed", "reason", problem)
			} else {
				logger.InfoContext(ctx, "LiveKit metrics available", "event", "media.metrics_recovered")
			}
			lastError = problem
		}
		// Align collection with chart intervals. Never backfill a missed tick.
		next := time.Now().Truncate(mediaStep * time.Second).Add(mediaStep * time.Second)
		select {
		case <-ctx.Done():
			return
		case <-time.After(time.Until(next)):
		}
	}
}

func (m *LiveKit) record(now int64, src *mediaSource, problem string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	tick := now / mediaStep
	s := m.slot(tick)
	s.data, s.covered = nil, 0
	m.status = problem
	if src != nil {
		m.status = "baseline"
		m.success = now
		if m.attempt/mediaStep+1 == tick {
			if delta, ok := src.since(m.previous); ok {
				s.data, m.status = delta, "ok"
				s.covered = min(mediaStep, now-m.attempt)
			}
		}
	}
	m.previous, m.attempt, m.cached = src, now, nil
	m.events.expire(now)
}

type mediaValue struct {
	Samples uint64  `json:"samples"`
	Value   float64 `json:"value"`
	Mean    float64 `json:"mean,omitempty"`
	Above   bool    `json:"above,omitempty"`
}

type mediaValues map[string]mediaValue

// Loss is the mean of LiveKit's per-stream interval percentages. Latencies
// use linear interpolation within the P95 bucket. Beyond the final finite
// bucket there is only a lower bound; never plot that as an exact value.
func (b mediaBatch) values(networkOnly bool) mediaValues {
	out := make(mediaValues)
	for _, key := range []string{"up_loss", "down_loss", "up_jitter", "down_jitter", "up_rtt", "down_rtt", "publish", "subscribe", "start"} {
		h := b[key]
		if h.count == 0 {
			continue
		}
		v := mediaValue{Samples: h.count}
		switch key {
		case "up_loss", "down_loss":
			v.Value = h.sum / float64(h.count)
		default:
			if networkOnly && (key == "publish" || key == "subscribe" || key == "start") {
				continue
			}
			v.Value, v.Above = h.p95()
			v.Mean = h.sum / float64(h.count)
			if key == "up_jitter" || key == "down_jitter" {
				v.Value /= 1000
				v.Mean /= 1000
			}
			v.Mean = math.Round(v.Mean*1e6) / 1e6
		}
		v.Value = math.Round(v.Value*1e6) / 1e6
		out[key] = v
	}
	return out
}

func (h distribution) p95() (float64, bool) {
	// With one observation (or all zeros) the sum gives the exact
	// percentile, even when the first bucket spans a full 100 ms.
	if h.count == 1 || h.sum == 0 {
		return h.sum, false
	}
	rank := .95 * float64(h.count)
	var lower, before float64
	for _, upper := range sortedBounds(h) {
		count := float64(h.buckets[upper])
		if count >= rank {
			estimate := lower + (upper-lower)*(rank-before)/(count-before)
			// A wide bucket can put the estimate above even the largest
			// possible observation. At least this many nonnegative samples
			// are at or above the nearest-rank percentile.
			tail := float64(h.count) - math.Ceil(rank) + 1
			return min(estimate, h.sum/tail), false
		}
		lower, before = upper, count
	}
	return lower, true
}

type mediaConnections struct {
	Active           uint64  `json:"active"`
	Success          uint64  `json:"success"`
	Failure          uint64  `json:"failure"`
	SignalFailure    uint64  `json:"signal_failure"`
	EstimatedResumes *uint64 `json:"estimated_resumes"`
}

type mediaWindow struct {
	Interval    int64             `json:"interval_seconds"`
	Covered     int64             `json:"covered_seconds"`
	Network     []mediaValues     `json:"history"`
	Values      mediaValues       `json:"values"`
	Connections *mediaConnections `json:"connections"`
	Events      *mediaEvents      `json:"events"`
}

type LiveKitStats struct {
	Status    string      `json:"status"`
	Attempt   int64       `json:"attempt_at"`
	Success   int64       `json:"success_at"`
	LastEvent int64       `json:"last_event_at"`
	End       int64       `json:"end_at"`
	Short     mediaWindow `json:"short"`
	Hour      mediaWindow `json:"hour"`
}

// Stats returns an immutable snapshot shared across admin polls in a tick.
func (m *LiveKit) Stats(now time.Time) *LiveKitStats {
	if m == nil || m.url == "" {
		return nil
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	tick := now.Unix() / mediaStep
	if m.cached != nil && m.cachedTick == tick {
		return m.cached
	}
	end := m.attempt / mediaStep
	status := m.status
	if m.attempt == 0 {
		end = tick
	}
	if tick-end >= 2 {
		end, status = tick, "stale"
	}
	m.cachedTick = tick
	m.cached = &LiveKitStats{
		Status: status, Attempt: m.attempt, Success: m.success, LastEvent: m.events.last, End: end * mediaStep,
		Short: m.window(end, tick, 300/mediaStep, 1), Hour: m.window(end, tick, mediaHour, 60/mediaStep),
	}
	return m.cached
}

func (m *LiveKit) window(end, now, length, group int64) mediaWindow {
	w := mediaWindow{Interval: group * mediaStep, Network: make([]mediaValues, 0, length/group)}
	total := make(mediaBatch)
	for first := end - length + 1; first <= end; first += group {
		point := make(mediaBatch)
		for tick := first; tick < first+group; tick++ {
			s := &m.history[tick%int64(len(m.history))]
			if s.tick != tick || s.data == nil {
				continue
			}
			w.Covered += s.covered
			for k, h := range s.data {
				point.add(k, h)
				total.add(k, h)
			}
		}
		w.Network = append(w.Network, point.values(true))
	}
	w.Values = total.values(false)
	if w.Covered > 0 {
		c := &mediaConnections{
			Active: total["rtc_active"].count, Success: total["rtc_success"].count,
			Failure: total["rtc_failure"].count, SignalFailure: total["signal_failure"].count,
		}
		// v1.13.11 increments active on initial activation AND session
		// resume. Initial success is recorded separately, slightly earlier.
		// Subtract over the whole window, never clamp per-scrape differences.
		if c.Active >= c.Success {
			n := c.Active - c.Success
			c.EstimatedResumes = &n
		}
		w.Connections = c
	}
	if m.events.last != 0 {
		w.Events = &mediaEvents{}
		for tick := now - length + 1; tick <= now; tick++ {
			s := &m.history[tick%int64(len(m.history))]
			if s.tick == tick {
				w.Events.merge(s.events)
			}
		}
	}
	return w
}
