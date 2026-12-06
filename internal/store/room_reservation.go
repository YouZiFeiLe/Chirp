package store

import (
	"context"
	"database/sql"
	"errors"
	"time"
)

// A reservation does not displace an active admission or give access to media.
func (s *Store) ReserveRoom(ctx context.Context, m Member, room string, seq, revision int64) (RoomAdmission, error) {
	var a RoomAdmission
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return a, err
	}
	defer tx.Rollback()
	if err := allowNewWork(ctx, tx); err != nil {
		return a, err
	}
	now := time.Now().Unix()
	var deadline, current, password int64
	err = tx.QueryRowContext(ctx, "SELECT m.credential_expires_at,m.room_join_sequence,r.password_revision FROM members m,room_settings r WHERE m.id=? AND m.login_id=? AND m.enabled=1 AND m.credential_expires_at>? AND r.room_id=? AND r.deleted=0", m.ID, m.LoginID, now, room).Scan(&deadline, &current, &password)
	if errors.Is(err, sql.ErrNoRows) || err == nil && seq <= current {
		return a, ErrAdmissionChanged
	}
	if err != nil {
		return a, err
	}
	if password != revision {
		return a, ErrRoomPasswordChanged
	}
	a = RoomAdmission{MemberID: m.ID, LoginID: m.LoginID, RoomID: room, JoinSequence: seq, ExpiresAt: min(deadline, now+30)}
	var previous int64
	var previousRoom string
	var until, previousRevision int64
	err = tx.QueryRowContext(ctx, "SELECT join_sequence,room_id,entry_id,expires_at,password_revision FROM room_join_reservations WHERE member_id=? AND login_id=?", m.ID, m.LoginID).Scan(&previous, &previousRoom, &a.EntryID, &until, &previousRevision)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return a, err
	}
	if err == nil && previous >= seq {
		if previous != seq || previousRoom != room || previousRevision != revision || until <= now {
			return a, ErrAdmissionChanged
		}
		a.ExpiresAt = until
		return a, tx.Commit()
	}
	a.EntryID = randomID("entry_", 24)
	_, err = tx.ExecContext(ctx, `INSERT INTO room_join_reservations(member_id,login_id,room_id,entry_id,join_sequence,password_revision,expires_at) VALUES(?,?,?,?,?,?,?)
        ON CONFLICT(member_id) DO UPDATE SET login_id=excluded.login_id,room_id=excluded.room_id,entry_id=excluded.entry_id,join_sequence=excluded.join_sequence,password_revision=excluded.password_revision,expires_at=excluded.expires_at`, m.ID, m.LoginID, room, a.EntryID, seq, revision, a.ExpiresAt)
	if err != nil {
		return a, err
	}
	return a, tx.Commit()
}

const validReservation = ` FROM room_join_reservations q JOIN members m ON m.id=q.member_id AND m.login_id=q.login_id
JOIN room_settings r ON r.room_id=q.room_id WHERE q.room_id=? AND q.member_id=? AND q.login_id=? AND q.entry_id=?
AND q.expires_at>unixepoch() AND m.enabled=1 AND m.credential_expires_at>unixepoch() AND m.room_join_sequence<q.join_sequence
AND r.deleted=0 AND r.password_revision=q.password_revision`

func (s *Store) ReservationAllowed(ctx context.Context, room string, m Member, entry string) (bool, error) {
	var ok bool
	err := s.db.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1"+validReservation+")", room, m.ID, m.LoginID, entry).Scan(&ok)
	return ok, err
}

// Commit under the hub lock. SQLite serializes password changes, kicks and
// competing joins with the decision, including other processes' writers.
func (s *Store) CommitReservation(ctx context.Context, room string, m Member, entry string, residents []string) error {
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err := allowNewWork(ctx, tx); err != nil {
		return err
	}
	var sequence, expires int64
	err = tx.QueryRowContext(ctx, "SELECT q.join_sequence,MIN(m.credential_expires_at,unixepoch()+?)"+validReservation, int64(AdmissionTTL/time.Second), room, m.ID, m.LoginID, entry).Scan(&sequence, &expires)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrAdmissionChanged
	}
	if err != nil {
		return err
	}
	now := time.Now().Unix()
	for _, id := range residents {
		member, login, old, ok := SplitAdmissionIdentity(id)
		if !ok {
			return ErrAdmissionChanged
		}
		var valid bool
		if err = tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1"+currentAdmission+")", member, login, old, room, now, now).Scan(&valid); err != nil {
			return err
		}
		if !valid {
			return ErrAdmissionChanged
		}
	}
	if err = activateAdmission(ctx, tx, RoomAdmission{m.ID, m.LoginID, room, entry, sequence, expires}); err != nil {
		return err
	}
	return s.commitChange(tx, "member/"+m.ID)
}

func (s *Store) CancelReservation(ctx context.Context, m Member, room, entry string) error {
	_, err := s.write(ctx, "DELETE FROM room_join_reservations WHERE member_id=? AND login_id=? AND room_id=? AND entry_id=?", m.ID, m.LoginID, room, entry)
	return err
}
