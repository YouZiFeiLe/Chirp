package store

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"
)

const (
	RemoveParticipant  = "remove_participant"
	RevokeLogin        = "revoke_login"
	EndRoomCall        = "end_room"
	operationLifetime  = 24 * time.Hour
	maxCleanupFailures = 5
)

var ErrOperationNotRetryable = errors.New("operation is not awaiting manual retry")

// AdminOperation is the entire public record. Only committed revocations exist
// in the table. Neither credentials nor the worker's exact targets are public.
type AdminOperation struct {
	ID                string `json:"id"`
	Kind              string `json:"kind"`
	RoomID            string `json:"room_id"`
	MemberID          string `json:"member_id"`
	Status            string `json:"status"`
	DatabaseCommitted bool   `json:"database_committed"`
	GroupDone         bool   `json:"group_done"`
	MediaDone         bool   `json:"media_done"`
	TargetCount       int    `json:"target_count"`
	Attempts          int    `json:"attempts"`
	CreatedAt         int64  `json:"created_at"`
	UpdatedAt         int64  `json:"updated_at"`
	LastFailureAt     int64  `json:"last_failure_at"`
	NextRetryAt       int64  `json:"next_retry_at"`
	ExpiresAt         int64  `json:"expires_at"`
}

// Read progress and both stage flags from the same SQLite snapshot.
const operationSelect = `SELECT o.id,o.kind,o.room_id,o.member_id,o.status,
    NOT EXISTS(SELECT 1 FROM admin_operation_entries e WHERE e.operation_id=o.id AND NOT e.group_done),
    NOT EXISTS(SELECT 1 FROM admin_operation_entries e WHERE e.operation_id=o.id AND NOT e.media_done),
    o.target_count,o.attempts,o.created_at,o.updated_at,o.last_failure_at,o.next_retry_at,o.expires_at
    FROM admin_operations o WHERE o.expires_at>unixepoch()`

func scanOperation(row interface{ Scan(...any) error }) (AdminOperation, error) {
	var o AdminOperation
	err := row.Scan(&o.ID, &o.Kind, &o.RoomID, &o.MemberID, &o.Status, &o.GroupDone, &o.MediaDone, &o.TargetCount, &o.Attempts, &o.CreatedAt, &o.UpdatedAt, &o.LastFailureAt, &o.NextRetryAt, &o.ExpiresAt)
	if errors.Is(err, sql.ErrNoRows) {
		return AdminOperation{}, ErrNotFound
	}
	o.DatabaseCommitted = err == nil
	return o, err
}

func (s *Store) AdminOperations(ctx context.Context) ([]AdminOperation, error) {
	rows, err := s.db.QueryContext(ctx, operationSelect+` ORDER BY CASE o.status WHEN 'pending' THEN 0 WHEN 'needs_attention' THEN 1 ELSE 2 END,o.updated_at DESC,o.rowid DESC LIMIT 100`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	ops := []AdminOperation{}
	for rows.Next() {
		op, err := scanOperation(rows)
		if err != nil {
			return nil, err
		}
		ops = append(ops, op)
	}
	return ops, rows.Err()
}

func (s *Store) AdminOperation(ctx context.Context, id string) (AdminOperation, error) {
	return scanOperation(s.db.QueryRowContext(ctx, operationSelect+" AND o.id=?", id))
}

// RevokeAndTrack freezes the affected identities and revokes their grants in
// one IMMEDIATE transaction. A restart or failed HTTP response cannot lose
// the cleanup work. No later retry executes the original mutation.
func (s *Store) RevokeAndTrack(ctx context.Context, adminSession, kind, roomID, identity string) (AdminOperation, error) {
	var member, login, entry string
	var ok bool
	switch kind {
	case RemoveParticipant:
		member, login, entry, ok = SplitAdmissionIdentity(identity)
		if !ok || !ValidRoomID(roomID) {
			return AdminOperation{}, ErrAdmissionChanged
		}
	case RevokeLogin:
		member, login, ok = strings.Cut(identity, ".")
		if !ok || member == "" || !strings.HasPrefix(login, "login_") || roomID != "" {
			return AdminOperation{}, ErrAdmissionChanged
		}
	case EndRoomCall:
		if !ValidRoomID(roomID) || identity != "" {
			return AdminOperation{}, ErrNotFound
		}
	default:
		return AdminOperation{}, ErrAdmissionChanged
	}
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return AdminOperation{}, err
	}
	defer tx.Rollback()
	if err = requireAdminSession(ctx, tx, adminSession); err != nil {
		return AdminOperation{}, err
	}
	if roomID != "" {
		var exists bool
		if err = tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM room_settings WHERE room_id=? AND deleted=0)", roomID).Scan(&exists); err != nil {
			return AdminOperation{}, err
		}
		if !exists {
			return AdminOperation{}, ErrNotFound
		}
	}
	id := randomID("op_", 18)
	now := time.Now().Unix()
	if _, err = tx.ExecContext(ctx, `INSERT INTO admin_operations(id,kind,room_id,member_id,status,created_at,updated_at,next_retry_at,expires_at)
        VALUES(?,?,?,?,'pending',?,?,?,?)`, id, kind, roomID, member, now, now, now, now+int64(operationLifetime/time.Second)); err != nil {
		return AdminOperation{}, err
	}

	scope := "member/" + member
	var result sql.Result
	switch kind {
	case RevokeLogin:
		result, err = tx.ExecContext(ctx, "UPDATE members SET login_id='',credential_expires_at=0 WHERE id=? AND login_id=?", member, login)
	case RemoveParticipant:
		result, err = tx.ExecContext(ctx, "DELETE FROM room_admissions WHERE room_id=? AND member_id=? AND login_id=? AND entry_id=?", roomID, member, login, entry)
	case EndRoomCall:
		scope = "room/" + roomID
		// Reservations can be in a hub's waiting list but have no media grant.
		result, err = tx.ExecContext(ctx, `INSERT INTO admin_operation_entries(operation_id,identity,media_done)
            SELECT ?,member_id||'.'||login_id||'.'||entry_id,0 FROM room_admissions WHERE room_id=?
            UNION ALL SELECT ?,member_id||'.'||login_id||'.'||entry_id,1 FROM room_join_reservations WHERE room_id=?`, id, roomID, id, roomID)
		if err != nil {
			return AdminOperation{}, err
		}
		if _, err = tx.ExecContext(ctx, "DELETE FROM room_join_reservations WHERE room_id=?", roomID); err != nil {
			return AdminOperation{}, err
		}
		_, err = tx.ExecContext(ctx, "DELETE FROM room_admissions WHERE room_id=?", roomID)
	}
	if err != nil {
		return AdminOperation{}, err
	}
	count, err := result.RowsAffected()
	if err != nil {
		return AdminOperation{}, err
	}
	if kind != EndRoomCall {
		if count != 1 {
			return AdminOperation{}, ErrAdmissionChanged
		}
		if _, err = tx.ExecContext(ctx, "INSERT INTO admin_operation_entries(operation_id,identity) VALUES(?,?)", id, identity); err != nil {
			return AdminOperation{}, err
		}
	}
	if _, err = tx.ExecContext(ctx, `UPDATE admin_operations SET target_count=?,status=CASE WHEN ?=0 THEN 'completed' ELSE 'pending' END,
        next_retry_at=CASE WHEN ?=0 THEN 0 ELSE next_retry_at END WHERE id=?`, count, count, count, id); err != nil {
		return AdminOperation{}, err
	}
	op, err := scanOperation(tx.QueryRowContext(ctx, operationSelect+" AND o.id=?", id))
	if err != nil {
		return AdminOperation{}, err
	}
	if err = s.commitChange(tx, scope); err != nil {
		return AdminOperation{}, err
	}
	return op, nil
}

func (s *Store) RetryAdminOperation(ctx context.Context, adminSession, id string) (AdminOperation, error) {
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return AdminOperation{}, err
	}
	defer tx.Rollback()
	if err = requireAdminSession(ctx, tx, adminSession); err != nil {
		return AdminOperation{}, err
	}
	err = changed(tx.ExecContext(ctx, `UPDATE admin_operations SET status='pending', failures=0, next_retry_at=unixepoch(),updated_at=unixepoch()
        WHERE id=? AND status='needs_attention' AND expires_at>unixepoch()`, id))
	if err != nil && !errors.Is(err, ErrNotFound) {
		return AdminOperation{}, err
	}
	op, readErr := scanOperation(tx.QueryRowContext(ctx, operationSelect+" AND o.id=?", id))
	if readErr != nil {
		return AdminOperation{}, readErr
	}
	if errors.Is(err, ErrNotFound) {
		return AdminOperation{}, ErrOperationNotRetryable
	}
	if err = tx.Commit(); err != nil {
		return AdminOperation{}, err
	}
	return op, nil
}

// CleanupTarget stays internal to the worker, even when an AdminOperation
// is serialized. Successful stages are never intentionally replayed.
type CleanupTarget struct {
	Identity  string `json:"-"`
	GroupDone bool   `json:"-"`
	MediaDone bool   `json:"-"`
}

// NextAdminCleanup has a single consumer in the one serving process. There
// is no in-flight lease to recover after a crash. Exact removals are idempotent.
func (s *Store) NextAdminCleanup(ctx context.Context) (AdminOperation, []CleanupTarget, error) {
	op, err := scanOperation(s.db.QueryRowContext(ctx, operationSelect+` AND o.status='pending' AND o.next_retry_at<=unixepoch()
        ORDER BY o.next_retry_at,o.created_at,o.rowid LIMIT 1`))
	if err != nil {
		return AdminOperation{}, nil, err
	}
	rows, err := s.db.QueryContext(ctx, "SELECT identity,group_done,media_done FROM admin_operation_entries WHERE operation_id=? ORDER BY identity", op.ID)
	if err != nil {
		return AdminOperation{}, nil, err
	}
	defer rows.Close()
	var targets []CleanupTarget
	for rows.Next() {
		var target CleanupTarget
		if err = rows.Scan(&target.Identity, &target.GroupDone, &target.MediaDone); err != nil {
			return AdminOperation{}, nil, err
		}
		targets = append(targets, target)
	}
	return op, targets, rows.Err()
}

// Recheck the exact grant immediately before cleanup. A newer login or a
// later room entry is never a substitute for the original target.
func (s *Store) AdminTargetInactive(ctx context.Context, op AdminOperation, identity string) (bool, error) {
	var active bool
	if op.Kind == RevokeLogin {
		err := s.db.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM members WHERE id=? AND id||'.'||login_id=?)", op.MemberID, identity).Scan(&active)
		return !active && err == nil, err
	}
	member, login, entry, ok := SplitAdmissionIdentity(identity)
	if !ok || !ValidRoomID(op.RoomID) {
		return false, ErrAdmissionChanged
	}
	err := s.db.QueryRowContext(ctx, `SELECT EXISTS(
        SELECT 1 FROM room_admissions WHERE member_id=?1 AND login_id=?2 AND entry_id=?3 AND room_id=?4
        UNION ALL
        SELECT 1 FROM room_join_reservations WHERE member_id=?1 AND login_id=?2 AND entry_id=?3 AND room_id=?4
    )`, member, login, entry, op.RoomID).Scan(&active)
	return !active && err == nil, err
}

// Save progress even when only some targets finished. No database transaction
// spans a media RPC. A failed commit leaves the original exact targets queued.
func (s *Store) FinishAdminCleanup(ctx context.Context, op AdminOperation, targets []CleanupTarget) error {
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var failures int
	if err = tx.QueryRowContext(ctx, "SELECT failures FROM admin_operations WHERE id=? AND attempts=? AND status='pending' AND expires_at>unixepoch()", op.ID, op.Attempts).Scan(&failures); err != nil {
		return err
	}
	for _, t := range targets {
		switch {
		case t.GroupDone && t.MediaDone:
			_, err = tx.ExecContext(ctx, "DELETE FROM admin_operation_entries WHERE operation_id=? AND identity=?", op.ID, t.Identity)
		case t.GroupDone || t.MediaDone:
			_, err = tx.ExecContext(ctx, "UPDATE admin_operation_entries SET group_done=MAX(group_done,?),media_done=MAX(media_done,?) WHERE operation_id=? AND identity=?", t.GroupDone, t.MediaDone, op.ID, t.Identity)
		}
		if err != nil {
			return err
		}
	}
	var pending bool
	if err = tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM admin_operation_entries WHERE operation_id=?)", op.ID).Scan(&pending); err != nil {
		return err
	}
	now := time.Now().Unix()
	status, next, last := "completed", int64(0), op.LastFailureAt
	if pending {
		failures++
		last = now
		status = "needs_attention"
		if failures < maxCleanupFailures {
			status = "pending"
			next = now + (1 << failures)
		}
	}
	if _, err = tx.ExecContext(ctx, `UPDATE admin_operations SET status=?,attempts=attempts+1,failures=?,updated_at=?,
        last_failure_at=?,next_retry_at=? WHERE id=?`, status, failures, now, last, next, op.ID); err != nil {
		return err
	}
	return tx.Commit()
}
