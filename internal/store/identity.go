package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
)

var ErrDeviceIdentity = errors.New("a valid previously authorized device identity is required")

func (s *Store) LoginDevice(ctx context.Context, memberID, loginID string) (identity.Device, error) {
	var result identity.Device
	var data []byte
	err := s.db.QueryRowContext(ctx, "SELECT i.device_identity FROM member_identities i JOIN members m ON m.id = i.member_id WHERE i.member_id = ? AND i.login_id = ? AND m.login_id = ? AND m.enabled = 1 AND m.credential_expires_at > ?", memberID, loginID, loginID, time.Now().Unix()).Scan(&data)
	if errors.Is(err, sql.ErrNoRows) {
		return result, ErrDeviceIdentity
	}
	if err != nil {
		return result, err
	}
	if json.Unmarshal(data, &result) != nil || result.Validate(time.Now()) != nil {
		return result, ErrDeviceIdentity
	}
	var banned bool
	if err = s.db.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM identity_blacklist WHERE (kind = 'account' AND subject = ?) OR (kind = 'device' AND subject = ?))", memberID, result.LeafKey()).Scan(&banned); err != nil {
		return result, err
	}
	if banned {
		return result, ErrBlacklisted
	}
	return result, nil
}
