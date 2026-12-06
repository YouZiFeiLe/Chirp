package store

import (
	"context"
	"fmt"
	"log/slog"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/logging"
)

const expiryBatchSize = 128
const walRetentionBytes = 16 << 20

func (s *Store) pruneExpired(ctx context.Context) (bool, error) {
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return false, err
	}
	defer tx.Rollback()
	cutoff := time.Now().Unix()
	var more bool
	// Only these tables expire as entire rows. Resumption challenges, attachment
	// files and authorization history each have their own lifecycle.
	for _, table := range [...]string{
		"passkey_ceremonies", "passkey_sessions", "client_authorizations",
		"identity_setups", "identity_signals", "room_admissions", "admin_operations",
	} {
		query := "DELETE FROM " + table + " WHERE rowid IN (SELECT rowid FROM " + table + " WHERE expires_at <= ? ORDER BY expires_at LIMIT ?)"
		result, err := tx.ExecContext(ctx, query, cutoff, expiryBatchSize)
		if err != nil {
			return false, fmt.Errorf("prune %s: %w", table, err)
		}
		n, err := result.RowsAffected()
		if err != nil {
			return false, err
		}
		more = more || n == expiryBatchSize
	}
	return more, tx.Commit()
}

type walCheckpoint struct {
	busy, frames, checkpointed int
}

// Report only the last scheduled attempt. Dashboard reads must never run a
// checkpoint or mistake unavailable WAL counters for an empty backlog.
type CheckpointStats struct {
	CheckedAt     int64 `json:"checked_at"`
	PendingFrames *int  `json:"pending_frames"`
}

func (s *Store) maintainSQLite(ctx context.Context) (walCheckpoint, error) {
	var wal walCheckpoint
	// A pooled connection might not have observed the foreground query plans.
	if _, err := s.db.ExecContext(ctx, "PRAGMA main.optimize(0x10002)"); err != nil {
		return wal, fmt.Errorf("optimize: %w", err)
	}
	err := s.db.QueryRowContext(ctx, "PRAGMA main.wal_checkpoint(PASSIVE)").Scan(&wal.busy, &wal.frames, &wal.checkpointed)
	return wal, err
}

// MonitorMaintenance runs only with the serving application. Each round is
// bounded and stops before the caller closes the business database.
func (s *Store) MonitorMaintenance(ctx context.Context, logger *slog.Logger) {
	logger = logger.With("module", "database")
	prune := logging.FailureTracker{Logger: logger, Event: "database.prune"}
	upkeep := logging.FailureTracker{Logger: logger, Event: "database.maintenance"}
	cleanup := time.NewTimer(0)
	defer cleanup.Stop()
	checkpoint := time.NewTimer(0)
	defer checkpoint.Stop()
	for ctx.Err() == nil {
		select {
		case <-ctx.Done():
			return
		case <-cleanup.C:
			work, cancel := context.WithTimeout(ctx, 3*time.Second)
			more, err := s.pruneExpired(work)
			cancel()
			prune.Observe(ctx, err)
			delay := 5 * time.Minute
			if err == nil && more {
				delay = 5 * time.Second
			}
			cleanup.Reset(delay)
		case <-checkpoint.C:
			work, cancel := context.WithTimeout(ctx, 3*time.Second)
			wal, err := s.maintainSQLite(work)
			cancel()
			sample := &CheckpointStats{CheckedAt: time.Now().Unix()}
			if err == nil && wal.busy == 0 && wal.frames >= wal.checkpointed && wal.checkpointed >= 0 {
				pending := wal.frames - wal.checkpointed
				sample.PendingFrames = &pending
			}
			s.checkpoint.Store(sample)
			upkeep.Observe(ctx, err)
			if err == nil && (wal.busy != 0 || wal.frames > wal.checkpointed) {
				logger.InfoContext(ctx, "SQLite checkpoint deferred remaining frames", "event", "database.checkpoint_pending",
					"wal_frames", wal.frames, "checkpointed_frames", wal.checkpointed)
			}
			checkpoint.Reset(time.Hour)
		}
	}
}
