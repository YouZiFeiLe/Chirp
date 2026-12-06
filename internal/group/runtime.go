package group

import (
	"sync/atomic"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/telemetry"
)

// These process counters survive room eviction, but reset on server restart.
type runtimeTotals struct {
	rotationsCompleted atomic.Uint64
	rotationTimeouts   atomic.Uint64
	authorityPauses    atomic.Uint64
	joinsCommitted     atomic.Uint64
}

// RuntimeStats contains aggregate operational data only. It is not an
// admission decision or evidence that a client can play audio.
type RuntimeStats struct {
	ActiveRooms        int                    `json:"active_rooms"`
	Participants       int                    `json:"participants"`
	Waiting            int                    `json:"waiting"`
	PendingJoins       int                    `json:"pending_joins"`
	RotatingRooms      int                    `json:"rotating_rooms"`
	SuspendedRooms     int                    `json:"suspended_rooms"`
	RotationsCompleted uint64                 `json:"rotations_completed"`
	RotationTimeouts   uint64                 `json:"rotation_timeouts"`
	AuthorityPauses    uint64                 `json:"authority_pauses"`
	JoinsCommitted     uint64                 `json:"joins_committed"`
	LeaseLatency       telemetry.LatencyStats `json:"lease_latency"`
	CommitLatency      telemetry.LatencyStats `json:"commit_latency"`
}

// Sample each room independently. Reading the dashboard must never advance a
// rotation, prune a queue, extend a heartbeat, or wake a subscriber.
func (s *Server) RuntimeStats() RuntimeStats {
	var stats RuntimeStats
	for _, h := range s.hubSnapshot() {
		h.mu.Lock()
		now := h.now()
		live := 0
		for _, p := range h.members {
			if now.Sub(p.lastSeen) < h.policy.HeartbeatTimeout {
				live++
			}
		}
		if live > 0 {
			stats.ActiveRooms++
			stats.Participants += live
			if h.suspended {
				stats.SuspendedRooms++
			}
			if h.rotation != nil && now.Before(h.rotation.deadline) {
				stats.RotatingRooms++
			}
		}
		if h.pending != nil && now.Before(h.pending.deadline) {
			stats.PendingJoins++
		}
		for _, q := range h.queue {
			if now.Before(q.until) {
				stats.Waiting++
			}
		}
		h.mu.Unlock()
	}
	stats.RotationsCompleted = s.totals.rotationsCompleted.Load()
	stats.RotationTimeouts = s.totals.rotationTimeouts.Load()
	stats.AuthorityPauses = s.totals.authorityPauses.Load()
	stats.JoinsCommitted = s.totals.joinsCommitted.Load()
	stats.LeaseLatency = s.leaseLatency.Stats()
	stats.CommitLatency = s.commitLatency.Stats()
	return stats
}
