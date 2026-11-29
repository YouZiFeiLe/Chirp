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

// These additive indexes are shared by fresh and existing schema-23 databases.
const expiryIndexes = `CREATE INDEX IF NOT EXISTS identity_setups_expiry ON identity_setups(expires_at);
CREATE INDEX IF NOT EXISTS identity_signals_expiry ON identity_signals(expires_at);
CREATE INDEX IF NOT EXISTS room_admissions_expiry ON room_admissions(expires_at);`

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
		"identity_setups", "identity_signals", "room_admissions",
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
			upkeep.Observe(ctx, err)
			if err == nil && (wal.busy != 0 || wal.frames > wal.checkpointed) {
				logger.InfoContext(ctx, "SQLite checkpoint deferred remaining frames", "event", "database.checkpoint_pending",
					"wal_frames", wal.frames, "checkpointed_frames", wal.checkpointed)
			}
			checkpoint.Reset(time.Hour)
		}
	}
}
