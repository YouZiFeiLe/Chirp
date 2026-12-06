package store

import (
	"context"
	"errors"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/telemetry"
)

var (
	ErrMaintenance   = errors.New("maintenance in progress")
	ErrWindowChanged = errors.New("maintenance settings changed")
	ErrWindowInvalid = errors.New("invalid maintenance duration or revision")
)

// DeadlineAt is a reminder for the operator. Neither the clock nor a restart
// can end a call, reopen admissions, or mark deployment complete.
type MaintenanceWindow struct {
	Revision   int64 `json:"revision"`
	Active     bool  `json:"active"`
	StartedAt  int64 `json:"started_at"`
	DeadlineAt int64 `json:"deadline_at"`
}

func readWindow(ctx context.Context, q rowReader) (MaintenanceWindow, error) {
	var w MaintenanceWindow
	err := q.QueryRowContext(ctx, "SELECT revision, started_at, deadline_at FROM maintenance_window WHERE id=1").Scan(&w.Revision, &w.StartedAt, &w.DeadlineAt)
	w.Active = w.StartedAt != 0
	return w, err
}

func (s *Store) Maintenance(ctx context.Context) (MaintenanceWindow, error) {
	return readWindow(ctx, s.db)
}

// CheckJoinStart avoids creating an empty media room during maintenance. A
// retry may already have committed while this request was being authenticated.
// JoinRoom still makes the final decision inside its write transaction.
func (s *Store) CheckJoinStart(ctx context.Context, m Member, room string, sequence int64) error {
	var blocked bool
	err := s.db.QueryRowContext(ctx, `SELECT started_at<>0 AND NOT EXISTS (
		SELECT 1 FROM room_admissions WHERE member_id=? AND login_id=? AND room_id=? AND join_sequence=? AND expires_at>unixepoch()
	) FROM maintenance_window WHERE id=1`, m.ID, m.LoginID, room, sequence).Scan(&blocked)
	if err != nil {
		return err
	}
	if blocked {
		return ErrMaintenance
	}
	return nil
}

// Call inside the same IMMEDIATE transaction that grants new work.
func allowNewWork(ctx context.Context, q rowReader) error {
	w, err := readWindow(ctx, q)
	if err != nil {
		return err
	}
	if w.Active {
		return ErrMaintenance
	}
	return nil
}

// SetMaintenance serializes the gate with admissions and file reservations.
// A stale tab cannot cancel or extend a newer window. Zero explicitly reopens.
func (s *Store) SetMaintenance(ctx context.Context, adminSession string, revision int64, minutes int) (MaintenanceWindow, error) {
	var zero MaintenanceWindow
	if revision < 0 || minutes < 0 || minutes > 1440 {
		return zero, ErrWindowInvalid
	}
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return zero, err
	}
	defer tx.Rollback()
	if err := requireAdminSession(ctx, tx, adminSession); err != nil {
		return zero, err
	}
	w, err := readWindow(ctx, tx)
	if err != nil {
		return zero, err
	}
	if w.Revision != revision {
		return zero, ErrWindowChanged
	}
	if minutes == 0 {
		w.StartedAt, w.DeadlineAt = 0, 0
	} else {
		now := time.Now().Unix()
		if !w.Active {
			w.StartedAt = now
		}
		w.DeadlineAt = now + int64(minutes)*60
		// Never revive a pre-maintenance candidate when the operator reopens.
		if _, err = tx.ExecContext(ctx, "DELETE FROM room_join_reservations"); err != nil {
			return zero, err
		}
	}
	w.Active = minutes != 0
	w.Revision++
	if _, err = tx.ExecContext(ctx, "UPDATE maintenance_window SET revision=?,started_at=?,deadline_at=? WHERE id=1", w.Revision, w.StartedAt, w.DeadlineAt); err != nil {
		return zero, err
	}
	if err = tx.Commit(); err != nil {
		return zero, err
	}
	s.changes.mu.Lock()
	invalidate(&s.changes.state)
	invalidate(&s.changes.admissions)
	s.changes.mu.Unlock()
	return w, nil
}

// Read the gate and outstanding work from a single SQLite snapshot. Counts
// deliberately include unfinished uploads until the transfer monitor retires them.
type RuntimeStats struct {
	WriterWait           telemetry.LatencyStats `json:"writer_wait"`
	Checkpoint           *CheckpointStats       `json:"checkpoint"`
	Maintenance          MaintenanceWindow      `json:"maintenance"`
	Admissions           int                    `json:"admissions"`
	Reservations         int                    `json:"reservations"`
	Uploads              int                    `json:"uploads"`
	Deliveries           int                    `json:"deliveries"`
	UnfinishedOperations int                    `json:"unfinished_operations"`
	NeedsAttention       int                    `json:"needs_attention"`
	ReservedBytes        int64                  `json:"reserved_bytes"`
	QuotaBytes           int64                  `json:"quota_bytes"`
	OpenConnections      int                    `json:"open_connections"`
	InUseConnections     int                    `json:"in_use_connections"`
	MaxConnections       int                    `json:"max_connections"`
	WaitCount            int64                  `json:"wait_count"`
	WaitMS               int64                  `json:"wait_ms"`
}

func (s *Store) RuntimeStats(ctx context.Context) (RuntimeStats, error) {
	var v RuntimeStats
	w := &v.Maintenance
	err := s.db.QueryRowContext(ctx, `SELECT revision,started_at,deadline_at,
 (SELECT count(*) FROM room_admissions a JOIN members m ON m.id=a.member_id AND m.login_id=a.login_id
 JOIN room_settings r ON r.room_id=a.room_id WHERE a.expires_at>unixepoch() AND m.credential_expires_at>unixepoch() AND m.enabled=1 AND r.deleted=0),
 (SELECT count(*) FROM room_join_reservations WHERE expires_at>unixepoch()),
 (SELECT count(*) FROM room_attachments WHERE state IN ('reserved','uploading','paused')),
 (SELECT count(*) FROM room_attachments WHERE state='completed'),
 (SELECT count(*) FROM admin_operations WHERE status!='completed' AND expires_at>unixepoch()),
 (SELECT count(*) FROM admin_operations WHERE status='needs_attention' AND expires_at>unixepoch()),
 (SELECT coalesce(sum(ciphertext_size),0) FROM room_attachments WHERE state IN ('reserved','uploading','paused','completed'))
 FROM maintenance_window WHERE id=1`).Scan(&w.Revision, &w.StartedAt, &w.DeadlineAt, &v.Admissions, &v.Reservations,
		&v.Uploads, &v.Deliveries, &v.UnfinishedOperations, &v.NeedsAttention, &v.ReservedBytes)
	if err != nil {
		return RuntimeStats{}, err
	}
	w.Active = w.StartedAt != 0
	v.QuotaBytes = AttachmentTotalQuota
	v.WriterWait = s.writerWait.Stats()
	v.Checkpoint = s.checkpoint.Load()
	stats := s.db.Stats()
	v.OpenConnections, v.InUseConnections = stats.OpenConnections, stats.InUse
	v.MaxConnections = stats.MaxOpenConnections
	v.WaitCount, v.WaitMS = stats.WaitCount, stats.WaitDuration.Milliseconds()
	return v, nil
}
