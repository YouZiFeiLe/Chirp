package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
)

type RoutedSignal struct {
	Sequence int64           `json:"sequence"`
	Signal   identity.Signal `json:"signal"`
}

const countSenderSignals = "SELECT count(*) FROM identity_signals WHERE sender=?"
const readRecipientSignals = "SELECT sequence,document FROM identity_signals WHERE recipient=? AND sequence>? AND expires_at>? ORDER BY sequence LIMIT 128"

func (s *Store) SendIdentitySignal(ctx context.Context, m Member, signal identity.Signal) error {
	if signal.Sender != m.ID || signal.Validate(time.Now()) != nil {
		return ErrDeviceIdentity
	}
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = activeLogin(ctx, tx, m); err != nil {
		return err
	}
	var data []byte
	var current identity.Device
	err = tx.QueryRowContext(ctx, "SELECT device_identity FROM member_identities WHERE member_id=? AND login_id=?", m.ID, m.LoginID).Scan(&data)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return err
	}
	if err != nil || json.Unmarshal(data, &current) != nil || current.Hash() != signal.Device.Hash() {
		return ErrDeviceIdentity
	}
	var both bool
	if err = tx.QueryRowContext(ctx, "SELECT count(*) = 2 FROM room_admissions a JOIN members m ON m.id=a.member_id WHERE a.room_id=? AND (a.member_id || '.' || a.login_id || '.' || a.entry_id) IN (?,?) AND m.login_id=a.login_id AND m.enabled=1 AND a.expires_at > unixepoch() AND m.credential_expires_at > unixepoch()", signal.RoomID, signal.SenderEntry, signal.RecipientEntry).Scan(&both); err != nil {
		return err
	}
	if !both {
		return ErrDeviceIdentity
	}
	if ParticipantMemberID(signal.SenderEntry) != m.ID || ParticipantMemberID(signal.RecipientEntry) != signal.Recipient {
		return ErrDeviceIdentity
	}
	if _, err = tx.ExecContext(ctx, "DELETE FROM identity_signals WHERE expires_at <= ?", time.Now().Unix()); err != nil {
		return err
	}
	var count int
	if err = tx.QueryRowContext(ctx, countSenderSignals, m.ID).Scan(&count); err != nil {
		return err
	}
	if count >= 2048 {
		return ErrCeremonyCapacity
	}
	data, err = json.Marshal(signal)
	if err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, "INSERT INTO identity_signals(sender,recipient,document,expires_at) VALUES(?,?,?,?)", m.ID, signal.Recipient, data, signal.ExpiresAt); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) IdentitySignals(ctx context.Context, m Member, after int64) ([]RoutedSignal, error) {
	rows, err := s.db.QueryContext(ctx, readRecipientSignals, m.ID, after, time.Now().Unix())
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []RoutedSignal{}
	for rows.Next() {
		var v RoutedSignal
		var data []byte
		if err = rows.Scan(&v.Sequence, &data); err != nil {
			return nil, err
		}
		if err = json.Unmarshal(data, &v.Signal); err != nil {
			return nil, err
		}
		result = append(result, v)
	}
	return result, rows.Err()
}
