package authorization

import (
	"context"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/telemetry"
)

// The management poll reads only account heads. Never replay private histories
// or consume a dedicated snapshot reader to collect statistics.
type RuntimeStats struct {
	Accounts             int                    `json:"accounts"`
	Records              int64                  `json:"records"`
	Bytes                int64                  `json:"account_bytes"`
	NearByteLimit        int                    `json:"near_byte_limit"`
	OrdinaryByteLimit    int                    `json:"ordinary_byte_limit"`
	NearVersionLimit     int                    `json:"near_version_limit"`
	OrdinaryVersionLimit int                    `json:"ordinary_version_limit"`
	CacheHits            uint64                 `json:"cache_hits"`
	CacheMisses          uint64                 `json:"cache_misses"`
	SnapshotLatency      telemetry.LatencyStats `json:"snapshot_latency"`
}

func (s *Server) RuntimeStats(ctx context.Context) (RuntimeStats, error) {
	stats := RuntimeStats{OrdinaryVersionLimit: MaxOrdinaryRecords, OrdinaryByteLimit: maxOrdinaryBytes, SnapshotLatency: s.snapshotLatency.Stats()}
	for _, c := range s.connections {
		stats.CacheHits += c.hits.Load()
		stats.CacheMisses += c.misses.Load()
	}
	err := s.db.QueryRowContext(ctx, `SELECT count(*),coalesce(sum(version),0),coalesce(sum(account_bytes),0),
		count(*) FILTER (WHERE version*10>=?*9),count(*) FILTER (WHERE account_bytes*10>=?*9)
		FROM authorization_accounts`, MaxOrdinaryRecords, maxOrdinaryBytes).
		Scan(&stats.Accounts, &stats.Records, &stats.Bytes, &stats.NearVersionLimit, &stats.NearByteLimit)
	return stats, err
}
