package httpapi

import "gitlab.youzifeile.cn/chirp/chirp-go/internal/telemetry"

// Aggregates only. Bytes include retried and partial ciphertext transfers.
type RuntimeStats struct {
	JoinLatency    telemetry.LatencyStats `json:"join_latency"`
	InFlight       int                    `json:"in_flight"`
	Limit          int                    `json:"limit"`
	ActiveFiles    int                    `json:"active_files"`
	PendingRemoval int                    `json:"pending_removal"`
	Uploaded       uint64                 `json:"uploaded_bytes"`
	Downloaded     uint64                 `json:"downloaded_bytes"`
	Busy           uint64                 `json:"busy"`
	Full           uint64                 `json:"slots_full"`
}

func (s *Server) RuntimeStats() RuntimeStats {
	v := RuntimeStats{JoinLatency: s.joinLatency.Stats()}
	f := s.attachments
	if f == nil {
		return v
	}
	v.InFlight, v.Limit = len(f.transfers), cap(f.transfers)
	v.Uploaded, v.Downloaded = f.uploaded.Load(), f.downloaded.Load()
	v.Full, v.Busy = f.full.Load(), f.busy.Load()
	f.mu.Lock()
	v.ActiveFiles = len(f.inUse)
	for _, u := range f.inUse {
		if u.discard {
			v.PendingRemoval++
		}
	}
	f.mu.Unlock()
	return v
}
