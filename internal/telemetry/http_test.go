package telemetry

import (
	"testing"
	"testing/synctest"
	"time"
)

func TestHTTPHistoryIncludesOnlyCompleteIntervals(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := NewHTTP()
		for _, code := range []int{200, 409, 503} {
			h.Begin()
			h.End(code, false, false, time.Millisecond)
		}
		if got := h.Stats(); len(got.History) != 0 || got.Latency.P99US != 1000 {
			t.Fatal(got)
		}
		time.Sleep(5 * time.Minute)
		got := h.Stats()
		if len(got.History) != 60 || got.EndAt != time.Now().Unix() || got.IntervalSeconds != 5 ||
			got.History[0] != (Responses{3, 1, 1}) || got.History[59].Total != 0 {
			t.Fatal(got)
		}
		h.Begin()
		h.End(204, false, false, 0)
		time.Sleep(5 * time.Second)
		got = h.Stats()
		if got.History[0].Total != 0 || got.History[59] != (Responses{Total: 1}) || got.Totals.Total != 4 {
			t.Fatal(got)
		}
		time.Sleep(time.Hour)
		for _, b := range h.Stats().History {
			if b.Total != 0 {
				t.Fatal("old bucket reappeared after idle period", b)
			}
		}
	})
}
