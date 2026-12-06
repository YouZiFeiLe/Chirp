package telemetry

import (
	"context"
	"errors"
	"io"
	"math"
	"net/http"
	"slices"
	"time"

	dto "github.com/prometheus/client_model/go"
	"github.com/prometheus/common/expfmt"
	"github.com/prometheus/common/model"
)

// Keep the scrape private. Only selected audio distributions and connection
// counters cross the aggregation boundary. Never forward raw labels or errors.
type mediaSource struct {
	node   string
	start  float64
	series map[seriesKey]distribution
}

type seriesKey struct{ metric, labels string }
type mediaBatch map[string]distribution

// Buckets are cumulative, excluding +Inf (represented by count). A plain
// counter uses count alone. Merge deltas before computing window percentiles.
type distribution struct {
	count   uint64
	sum     float64
	buckets map[float64]uint64
}

func (b mediaBatch) add(key string, h distribution) {
	if h.count == 0 {
		return
	}
	d := b[key]
	d.count += h.count
	d.sum += h.sum
	if len(h.buckets) != 0 && d.buckets == nil {
		d.buckets = make(map[float64]uint64)
	}
	for upper, count := range h.buckets {
		d.buckets[upper] += count
	}
	b[key] = d
}

func (h distribution) subtract(old distribution) (distribution, bool) {
	if h.count < old.count || h.sum < old.sum || (old.buckets != nil && len(old.buckets) != len(h.buckets)) {
		return distribution{}, false
	}
	d := distribution{count: h.count - old.count, sum: h.sum - old.sum}
	if len(h.buckets) == 0 {
		return d, true
	}
	d.buckets = make(map[float64]uint64, len(h.buckets))
	var prev uint64
	for _, upper := range sortedBounds(h) {
		before, ok := old.buckets[upper]
		n := h.buckets[upper] - before
		if (!ok && old.buckets != nil) || h.buckets[upper] < before || n < prev || n > d.count {
			return distribution{}, false
		}
		d.buckets[upper], prev = n, n
	}
	return d, true
}

func sortedBounds(h distribution) []float64 {
	bounds := make([]float64, 0, len(h.buckets))
	for bound := range h.buckets {
		bounds = append(bounds, bound)
	}
	slices.Sort(bounds)
	return bounds
}

// New label sets start at zero in LiveKit. A restart, vanished series or
// counter reset breaks continuity. Use the new scrape only as a baseline.
func (s *mediaSource) since(old *mediaSource) (mediaBatch, bool) {
	if old == nil || s.node != old.node || s.start != old.start {
		return nil, false
	}
	for k := range old.series {
		if _, ok := s.series[k]; !ok {
			return nil, false
		}
	}
	out := make(mediaBatch)
	for key, current := range s.series {
		d, ok := current.subtract(old.series[key])
		if !ok {
			return nil, false
		}
		out.add(key.metric, d)
	}
	return out, true
}

var metricsClient = &http.Client{
	Timeout:       4 * time.Second,
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}

func scrapeMedia(ctx context.Context, url string) (*mediaSource, string) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, "unreachable"
	}
	req.Header.Set("Accept", "text/plain; version=0.0.4")
	res, err := metricsClient.Do(req)
	if err != nil {
		return nil, "unreachable"
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return nil, "http_error"
	}
	limited := &io.LimitedReader{R: res.Body, N: 4 << 20}
	src, err := parseMedia(limited)
	if err != nil || limited.N == 0 {
		return nil, "invalid"
	}
	return src, ""
}

var errMediaFormat = errors.New("invalid LiveKit metrics")

func labelsOf(m *dto.Metric) model.LabelSet {
	labels := make(model.LabelSet, len(m.Label))
	for _, label := range m.Label {
		labels[model.LabelName(label.GetName())] = model.LabelValue(label.GetValue())
	}
	return labels
}

func mediaKey(name string, labels model.LabelSet) string {
	if name == "livekit_participant_join_total" {
		switch state := string(labels["state"]); state {
		case "rtc_success", "rtc_failure", "rtc_active":
			return state
		case "signal_failed", "signal_validation_failed", "signal_upgrade_failed", "signal_write_initial_response_failed":
			return "signal_failure"
		}
		return ""
	}
	if labels["type"] != "AUDIO" {
		return ""
	}
	direction := string(labels["direction"])
	if name == "livekit_pubsubtime_ms" {
		switch direction {
		case "publish", "subscribe":
			return direction
		case "subscribe-stream-start":
			return "start"
		}
		return ""
	}
	prefix := map[string]string{"incoming": "up_", "outgoing": "down_"}[direction]
	if prefix == "" {
		return ""
	}
	switch name {
	case "livekit_packet_loss_percent":
		return prefix + "loss"
	case "livekit_jitter_us":
		return prefix + "jitter"
	case "livekit_rtt_ms":
		return prefix + "rtt"
	}
	return ""
}

func parseMedia(r io.Reader) (*mediaSource, error) {
	parser := expfmt.NewTextParser(model.UTF8Validation)
	families, err := parser.TextToMetricFamilies(r)
	if err != nil {
		return nil, errMediaFormat
	}
	// This gauge exists even on an idle node. An HTML response or another
	// exporter's metrics must never be interpreted as a healthy idle SFU.
	rooms := families["livekit_room_total"].GetMetric()
	if len(rooms) != 1 || rooms[0].Gauge == nil {
		return nil, errMediaFormat
	}
	s := &mediaSource{node: string(labelsOf(rooms[0])["node_id"]), series: make(map[seriesKey]distribution)}
	if s.node == "" {
		return nil, errMediaFormat
	}
	if start := families["process_start_time_seconds"].GetMetric(); len(start) == 1 {
		s.start = start[0].GetGauge().GetValue()
	}
	for _, name := range []string{"livekit_packet_loss_percent", "livekit_jitter_us", "livekit_rtt_ms", "livekit_pubsubtime_ms", "livekit_participant_join_total"} {
		for _, m := range families[name].GetMetric() {
			labels := labelsOf(m)
			key := mediaKey(name, labels)
			if key == "" {
				continue
			}
			id := seriesKey{key, labels.String()}
			if _, exists := s.series[id]; exists || len(s.series) >= 4096 {
				return nil, errMediaFormat
			}
			if name == "livekit_participant_join_total" {
				n := m.GetCounter().GetValue()
				if m.Counter == nil || !(n >= 0 && n < 1<<53) || n != math.Trunc(n) {
					return nil, errMediaFormat
				}
				s.series[id] = distribution{count: uint64(n)}
				continue
			}
			h := m.GetHistogram()
			if h == nil || h.SampleCount == nil || h.SampleSum == nil || len(h.Bucket) > 64 {
				return nil, errMediaFormat
			}
			d := distribution{count: h.GetSampleCount(), sum: h.GetSampleSum(), buckets: make(map[float64]uint64)}
			if !(d.sum >= 0 && d.sum <= math.MaxFloat32) || d.count >= 1<<53 || (d.count == 0 && d.sum != 0) {
				return nil, errMediaFormat
			}
			for _, b := range h.Bucket {
				upper, n := b.GetUpperBound(), b.GetCumulativeCount()
				if math.IsInf(upper, 1) {
					if n != d.count {
						return nil, errMediaFormat
					}
					continue
				}
				if _, dup := d.buckets[upper]; dup || !(upper >= 0 && upper <= math.MaxFloat32) || n > d.count {
					return nil, errMediaFormat
				}
				d.buckets[upper] = n
			}
			if len(d.buckets) == 0 {
				return nil, errMediaFormat
			}
			var previous uint64
			for _, upper := range sortedBounds(d) {
				if d.buckets[upper] < previous {
					return nil, errMediaFormat
				}
				previous = d.buckets[upper]
			}
			s.series[id] = d
		}
	}
	return s, nil
}
