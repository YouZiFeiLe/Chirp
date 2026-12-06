package telemetry

import "testing"

func TestBoundedPercentiles(t *testing.T) {
	var l Latency
	if l.Stats() != (LatencyStats{}) {
		t.Fatal("empty")
	}
	for i := 1; i <= 100; i++ {
		l.observe(int64(i))
	}
	if got := l.Stats(); got.P95US != 95 || got.P99US != 99 {
		t.Fatal(got)
	}
	for range 256 {
		l.observe(7)
	}
	if got := l.Stats(); got.Count != 356 || got.Samples != 256 || got.P95US != 7 || got.P99US != 7 {
		t.Fatal(got)
	}
}
