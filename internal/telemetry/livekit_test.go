package telemetry

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

const idleMedia = `# TYPE livekit_room_total gauge
livekit_room_total{node_id="private-node",node_type="SERVER"} 0
# TYPE process_start_time_seconds gauge
process_start_time_seconds 1234
`

func source(t *testing.T, extra string) *mediaSource {
	t.Helper()
	s, err := parseMedia(strings.NewReader(idleMedia + extra))
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func histogram(name, direction, kind string, count, low, high int, sum float64) string {
	labels := fmt.Sprintf(`node_id="private-node",country="",direction="%s",source="MICROPHONE",type="%s"`, direction, kind)
	return fmt.Sprintf(`# TYPE %[1]s histogram
%[1]s_bucket{%[2]s,le="1000"} %[3]d
%[1]s_bucket{%[2]s,le="10000"} %[4]d
%[1]s_bucket{%[2]s,le="+Inf"} %[5]d
%[1]s_sum{%[2]s} %[6]f
%[1]s_count{%[2]s} %[5]d
`, name, labels, low, high, count, sum)
}

func TestLiveKitAudioDeltasAndWindows(t *testing.T) {
	const base int64 = 1800000000
	m := NewLiveKit("http://private-node/metrics")
	input := func(n int) *mediaSource {
		return source(t, histogram("livekit_packet_loss_percent", "incoming", "AUDIO", n, n, n, float64(n)*.25)+
			histogram("livekit_jitter_us", "outgoing", "AUDIO", n, 0, n, float64(n)*4500)+
			histogram("livekit_rtt_ms", "incoming", "VIDEO", n, n, n, float64(n)*15)+
			fmt.Sprintf(`# TYPE livekit_participant_join_total counter
livekit_participant_join_total{state="rtc_success",sdk="GO"} %d
livekit_participant_join_total{state="rtc_active"} %d
livekit_participant_join_total{state="rtc_failure"} %d
livekit_participant_join_total{state="signal_validation_failed"} %d
livekit_participant_join_total{state="signal_failed"} %d
livekit_participant_join_total{state="rtc_canceled"} 700
`, n, n*2, n, n, n))
	}
	m.record(base, input(300), "")
	v := m.Stats(time.Unix(base, 0))
	if v.Status != "baseline" || v.Short.Connections != nil || len(v.Short.Values) != 0 {
		t.Fatal("inherited pre-start counts")
	}
	m.record(base+15, input(310), "")
	m.record(base+30, input(320), "")
	v = m.Stats(time.Unix(base+30, 0))
	loss, jitter := v.Short.Values["up_loss"], v.Short.Values["down_jitter"]
	if v.Status != "ok" || v.Short.Covered != 30 || len(v.Short.Values) != 2 || loss.Samples != 20 || loss.Value != .25 || jitter.Mean != 4.5 || jitter.Value != 9.55 {
		t.Fatal(v.Short.Values)
	}
	c := v.Short.Connections
	if c == nil || c.Success != 20 || c.Failure != 20 || c.SignalFailure != 40 || c.EstimatedResumes == nil || *c.EstimatedResumes != 20 {
		t.Fatal(c)
	}
	if len(v.Short.Network) != 20 || len(v.Hour.Network) != 60 || v.Hour.Network[59]["up_loss"].Samples != 20 || v.Short.Network[19]["up_loss"].Samples != 10 {
		t.Fatal("wrong chart aggregation")
	}
	data, err := json.Marshal(v)
	if err != nil || strings.Contains(string(data), "private-node") {
		t.Fatal("invalid or identifiable report", err)
	}
	v = m.Stats(time.Unix(base+350, 0))
	if v.Status != "stale" || v.Short.Connections != nil || len(v.Short.Values) != 0 || v.Hour.Values["up_loss"].Samples != 20 {
		t.Fatal("window expiry")
	}
	if v = m.Stats(time.Unix(base+3700, 0)); v.Hour.Covered != 0 || len(v.Hour.Values) != 0 {
		t.Fatal("expired history survived")
	}
}

func TestLiveKitIdleNewSeriesAndGaps(t *testing.T) {
	const base int64 = 1800000000
	m := NewLiveKit("enabled")
	empty := source(t, "")
	m.record(base, empty, "")
	m.record(base+15, empty, "")
	v := m.Stats(time.Unix(base+15, 0))
	if v.Short.Connections == nil || len(v.Short.Values) != 0 || v.Short.Events != nil {
		t.Fatal("idle, missing feedback and absent webhooks must be distinct")
	}
	media := func(n int) *mediaSource {
		return source(t, histogram("livekit_pubsubtime_ms", "subscribe-stream-start", "AUDIO", n, n, n, float64(n)*11)+
			histogram("livekit_packet_loss_percent", "outgoing", "AUDIO", n, n, n, 0))
	}
	m.record(base+30, media(1), "")
	v = m.Stats(time.Unix(base+30, 0))
	if v.Short.Values["start"].Value != 11 || v.Short.Values["down_loss"].Samples != 1 || v.Short.Values["down_loss"].Value != 0 {
		t.Fatal(v.Short.Values)
	}
	if _, ok := v.Short.Network[19]["start"]; ok {
		t.Fatal("media timing in network graph")
	}
	m.record(base+45, nil, "unreachable")
	v = m.Stats(time.Unix(base+45, 0))
	if v.Status != "unreachable" || v.Success != base+30 || v.Attempt != base+45 || len(v.Short.Network[19]) != 0 {
		t.Fatal("lost failure state")
	}
	m.record(base+60, media(420), "") // recovery baseline
	m.record(base+75, media(4), "")   // counter reset
	restarted := media(500)
	restarted.start++
	m.record(base+90, restarted, "")
	m.record(base+120, media(800), "") // missed scrape
	m.record(base+135, media(801), "")
	v = m.Stats(time.Unix(base+135, 0))
	if v.Short.Values["start"].Samples != 2 || v.Short.Covered != 45 || v.Status != "ok" {
		t.Fatal(v.Short)
	}
}

func TestLiveKitCombinesDistributionsBeforeEstimating(t *testing.T) {
	m := NewLiveKit("enabled")
	base := int64(1800000000)
	m.record(base, source(t, ""), "")
	m.record(base+15, source(t, histogram("livekit_rtt_ms", "incoming", "AUDIO", 19, 19, 19, 380)), "")
	m.record(base+30, source(t, histogram("livekit_rtt_ms", "incoming", "AUDIO", 20, 19, 19, 20380)), "")
	v := m.Stats(time.Unix(base+30, 0))
	if got := v.Hour.Values["up_rtt"]; got.Value != 1000 || got.Above || got.Samples != 20 {
		t.Fatal(got)
	}
	m.record(base+45, source(t, histogram("livekit_rtt_ms", "incoming", "AUDIO", 21, 19, 19, 40380)), "")
	if got := m.Stats(time.Unix(base+45, 0)).Short.Values["up_rtt"]; got.Value != 10000 || !got.Above {
		t.Fatal(got)
	}
}

func TestLiveKitSparseTimingAndDelayedActivation(t *testing.T) {
	m := NewLiveKit("enabled")
	base := int64(1800000000)
	m.record(base, source(t, ""), "")
	series := histogram("livekit_jitter_us", "incoming", "AUDIO", 5, 4, 5, 3754)
	joined := "# TYPE livekit_participant_join_total counter\nlivekit_participant_join_total{state=\"rtc_success\"} 1\n"
	m.record(base+15, source(t, series+joined), "")
	first := m.Stats(time.Unix(base+15, 0)).Short
	if v := first.Values["up_jitter"]; v.Value > 3.754 || v.Value < 1 {
		t.Fatal("impossible percentile", v)
	}
	if first.Connections.EstimatedResumes != nil {
		t.Fatal("inconsistent activation count should be unknown")
	}
	m.record(base+30, source(t, series+joined+"livekit_participant_join_total{state=\"rtc_active\"} 1\n"), "")
	c := m.Stats(time.Unix(base+30, 0)).Short.Connections
	if c.Active != 1 || c.EstimatedResumes == nil || *c.EstimatedResumes != 0 {
		t.Fatal("delayed activation counted as resume", c)
	}
}

func TestLiveKitScrapeValidation(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/metrics":
			fmt.Fprint(w, idleMedia)
		case "/html":
			fmt.Fprint(w, "<html>login</html>")
		case "/wrong":
			fmt.Fprint(w, "up 1\n")
		case "/invalid":
			fmt.Fprint(w, idleMedia+histogram("livekit_jitter_us", "incoming", "AUDIO", 1, 2, 2, 4))
		case "/large":
			fmt.Fprint(w, idleMedia+"# "+strings.Repeat("x", 4<<20))
		case "/redirect":
			http.Redirect(w, r, "/metrics", http.StatusFound)
		default:
			http.Error(w, "untrusted detail", 503)
		}
	}))
	defer server.Close()
	for _, tc := range []struct{ path, want string }{
		{"/metrics", ""}, {"/html", "invalid"}, {"/wrong", "invalid"}, {"/invalid", "invalid"}, {"/large", "invalid"}, {"/redirect", "http_error"}, {"/failure", "http_error"},
	} {
		t.Run(tc.path, func(t *testing.T) {
			src, problem := scrapeMedia(t.Context(), server.URL+tc.path)
			if problem != tc.want || (src != nil) != (problem == "") {
				t.Fatalf("got %q, want %q", problem, tc.want)
			}
		})
	}
}

func TestLiveKitMonitorCancelsInFlightRequest(t *testing.T) {
	if NewLiveKit("").Stats(time.Now()) != nil {
		t.Fatal("disabled collector reported data")
	}
	started := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		<-r.Context().Done()
	}))
	defer server.Close()
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	done := make(chan struct{})
	go func() { defer close(done); NewLiveKit(server.URL).Monitor(ctx, slog.Default()) }()
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		t.Fatal("monitor did not start")
	}
	cancel()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("monitor did not cancel")
	}
}
