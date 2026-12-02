package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"time"
)

const DeviceAuthorizationTTL = 3 * time.Minute
const deviceAuthorizationPurpose = "client-device-v1"

var ErrInvalidDeviceAuthorization = errors.New("device authorization is invalid or expired")
var ErrDeviceAuthorizationPending = errors.New("device authorization is awaiting approval")

type DeviceAuthorization struct {
	RequestID string `json:"request_id"`
	ExpiresAt int64  `json:"expires_at"`
}

type deviceAuthorizationState struct {
	Purpose       string `json:"purpose"`
	CodeChallenge string `json:"code_challenge"`
	ClientID      string `json:"client_id"`
	MemberID      string `json:"member_id,omitempty"`
}

// A separate hash namespace prevents a public QR request from being consumed
// as a browser ceremony cookie, while sharing the bounded temporary store.
func deviceAuthorizationKey(id string) string { return deviceAuthorizationPurpose + ":" + id }

func (s *Store) BeginDeviceAuthorization(ctx context.Context, challenge, clientID string) (DeviceAuthorization, error) {
	if !validCodeChallenge(challenge) || clientRedirectURI(clientID) == "" {
		return DeviceAuthorization{}, ErrInvalidDeviceAuthorization
	}
	id := randomID("", 32)
	payload, err := json.Marshal(deviceAuthorizationState{Purpose: deviceAuthorizationPurpose, CodeChallenge: challenge, ClientID: clientID})
	if err != nil {
		return DeviceAuthorization{}, err
	}
	expires := time.Now().Add(DeviceAuthorizationTTL)
	if err = s.SavePasskeyCeremony(ctx, deviceAuthorizationKey(id), "", "login", payload, expires); err != nil {
		return DeviceAuthorization{}, err
	}
	return DeviceAuthorization{RequestID: id, ExpiresAt: expires.Unix()}, nil
}

func readDeviceAuthorization(ctx context.Context, reader rowReader, id string) (deviceAuthorizationState, error) {
	var state deviceAuthorizationState
	if !validCodeChallenge(id) {
		return state, ErrInvalidDeviceAuthorization
	}
	var payload []byte
	err := reader.QueryRowContext(ctx, "SELECT payload FROM passkey_ceremonies WHERE token_hash = ? AND kind = 'login' AND expires_at > ?", tokenHash(deviceAuthorizationKey(id)), time.Now().Unix()).Scan(&payload)
	if errors.Is(err, sql.ErrNoRows) {
		return state, ErrInvalidDeviceAuthorization
	}
	if err != nil {
		return state, err
	}
	if json.Unmarshal(payload, &state) != nil || state.Purpose != deviceAuthorizationPurpose || clientRedirectURI(state.ClientID) == "" || !validCodeChallenge(state.CodeChallenge) {
		return state, ErrInvalidDeviceAuthorization
	}
	return state, nil
}

func (s *Store) DeviceAuthorizationPending(ctx context.Context, id string) error {
	state, err := readDeviceAuthorization(ctx, s.db, id)
	if err == nil && state.MemberID != "" {
		return ErrInvalidDeviceAuthorization
	}
	return err
}

func (s *Store) ApproveDeviceAuthorization(ctx context.Context, id string, account PasskeyAccount, credentialJSON []byte) error {
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	state, err := readDeviceAuthorization(ctx, tx, id)
	if err != nil {
		return err
	}
	if state.MemberID != "" {
		return ErrInvalidDeviceAuthorization
	}
	member, err := recordPasskeyAssertion(ctx, tx, account, credentialJSON)
	if err != nil {
		return err
	}
	state.MemberID = member.ID
	payload, err := json.Marshal(state)
	if err != nil {
		return err
	}
	result, err := tx.ExecContext(ctx, "UPDATE passkey_ceremonies SET payload = ? WHERE token_hash = ? AND expires_at > ?", payload, tokenHash(deviceAuthorizationKey(id)), time.Now().Unix())
	if err = changed(result, err); errors.Is(err, ErrNotFound) {
		return ErrInvalidDeviceAuthorization
	} else if err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) CancelDeviceAuthorization(ctx context.Context, id, verifier string) error {
	if !validCodeChallenge(id) || len(verifier) < 43 || len(verifier) > 128 || !pkceText(verifier) {
		return ErrInvalidDeviceAuthorization
	}
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	state, err := readDeviceAuthorization(ctx, tx, id)
	if errors.Is(err, ErrInvalidDeviceAuthorization) {
		return nil // Already expired, consumed, or cancelled.
	}
	if err != nil {
		return err
	}
	if !verifyPKCE(state.CodeChallenge, verifier) {
		return ErrInvalidDeviceAuthorization
	}
	if _, err = tx.ExecContext(ctx, "DELETE FROM passkey_ceremonies WHERE token_hash = ?", tokenHash(deviceAuthorizationKey(id))); err != nil {
		return err
	}
	return tx.Commit()
}

func revokeDeviceAuthorizations(ctx context.Context, tx *sql.Tx, memberID string) error {
	rows, err := tx.QueryContext(ctx, "SELECT token_hash, payload FROM passkey_ceremonies WHERE kind = 'login'")
	if err != nil {
		return err
	}
	var keys [][]byte
	for rows.Next() {
		var key, payload []byte
		if err = rows.Scan(&key, &payload); err != nil {
			rows.Close()
			return err
		}
		var state deviceAuthorizationState
		if json.Unmarshal(payload, &state) == nil && state.Purpose == deviceAuthorizationPurpose && state.MemberID == memberID {
			keys = append(keys, key)
		}
	}
	err = rows.Err()
	rows.Close()
	if err != nil {
		return err
	}
	for _, key := range keys {
		if _, err = tx.ExecContext(ctx, "DELETE FROM passkey_ceremonies WHERE token_hash = ?", key); err != nil {
			return err
		}
	}
	return nil
}
