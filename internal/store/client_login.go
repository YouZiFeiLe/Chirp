package store

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"strings"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
)

const ClientCredentialTTL = 20 * time.Hour
const AppleClientRedirectURI = "cn.youzifeile.chirp://auth/callback"
const AppleClientID = "chirp-apple"
const WindowsClientRedirectURI = "cn.youzifeile.chirp.windows://auth/callback"
const WindowsClientID = "chirp-windows"
const AndroidClientID = "chirp-android"
const AndroidClientRedirectURI = "cn.youzifeile.chirp.android://auth/callback"

var ErrInvalidAuthorization = errors.New("client authorization is invalid or expired")

type ClientAuthorization struct {
	ClientID            string `json:"client_id"`
	RedirectURI         string `json:"redirect_uri"`
	State               string `json:"state"`
	CodeChallenge       string `json:"code_challenge"`
	CodeChallengeMethod string `json:"code_challenge_method"`
}

func (a ClientAuthorization) Valid() bool {
	return ValidClientRedirect(a.ClientID, a.RedirectURI) && a.CodeChallengeMethod == "S256" &&
		validCodeChallenge(a.CodeChallenge) && len(a.State) >= 32 && len(a.State) <= 128 && pkceText(a.State)
}

// ValidClientRedirect binds a native callback to the client that requested it.
func ValidClientRedirect(clientID, redirect string) bool {
	return redirect != "" && redirect == clientRedirectURI(clientID)
}

func clientRedirectURI(clientID string) string {
	switch clientID {
	case AppleClientID:
		return AppleClientRedirectURI
	case WindowsClientID:
		return WindowsClientRedirectURI
	case AndroidClientID:
		return AndroidClientRedirectURI
	default:
		return ""
	}
}

// ClientID returns the native client identifier for the platform, or an empty string for an unknown platform.
func (c ClientIdentity) ClientID() string {
	switch c.Platform {
	case "ios", "macos":
		return AppleClientID
	case WindowsClientPlatform:
		return WindowsClientID
	case AndroidClientPlatform:
		return AndroidClientID
	default:
		return ""
	}
}

func pkceText(value string) bool {
	return value != "" && !strings.ContainsFunc(value, func(c rune) bool {
		return !(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || strings.ContainsRune("-._~", c))
	})
}

type ClientLogin struct {
	Member      Member          `json:"member"`
	Credential  string          `json:"credential"`
	ExpiresAt   int64           `json:"expires_at"`
	Device      identity.Device `json:"device_identity"`
	ResumeToken string          `json:"resume_token,omitempty"`
}

// CreateClientAuthorization commits an assertion update and a single-use code.
// Redeeming the code starts identity setup. Only activation replaces a login.
func (s *Store) CreateClientAuthorization(ctx context.Context, account PasskeyAccount, credentialJSON []byte, authorization ClientAuthorization) (string, error) {
	if !authorization.Valid() {
		return "", ErrInvalidAuthorization
	}
	code := randomID("", 32)
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return "", err
	}
	defer tx.Rollback()
	member, err := recordPasskeyAssertion(ctx, tx, account, credentialJSON)
	if err != nil {
		return "", err
	}
	if _, err = tx.ExecContext(ctx, "DELETE FROM client_authorizations WHERE member_id = ? OR expires_at <= ?", member.ID, time.Now().Unix()); err != nil {
		return "", err
	}
	if _, err = tx.ExecContext(ctx, "INSERT INTO client_authorizations(code_hash, member_id, client_id, code_challenge, expires_at) VALUES(?, ?, ?, ?, ?)", tokenHash(code), member.ID, authorization.ClientID, authorization.CodeChallenge, time.Now().Add(time.Minute).Unix()); err != nil {
		return "", err
	}
	return code, tx.Commit()
}

func validCodeChallenge(challenge string) bool {
	if len(challenge) != 43 {
		return false
	}
	decoded, err := base64.RawURLEncoding.Strict().DecodeString(challenge)
	return err == nil && len(decoded) == 32
}

func verifyPKCE(challenge, verifier string) bool {
	if len(verifier) < 43 || len(verifier) > 128 || !pkceText(verifier) {
		return false
	}
	digest := sha256.Sum256([]byte(verifier))
	return subtle.ConstantTimeCompare([]byte(base64.RawURLEncoding.EncodeToString(digest[:])), []byte(challenge)) == 1
}

func readPendingClientAuthorization(ctx context.Context, tx *sql.Tx, code, clientID string) (string, string, error) {
	var memberID, challenge string
	err := tx.QueryRowContext(ctx, `
		SELECT member_id, code_challenge FROM client_authorizations
		WHERE code_hash = ? AND client_id = ? AND code_challenge <> '' AND expires_at > ?`,
		tokenHash(code), clientID, time.Now().Unix()).Scan(&memberID, &challenge)
	if errors.Is(err, sql.ErrNoRows) {
		return "", "", ErrInvalidAuthorization
	}
	return memberID, challenge, err
}

func consumeClientAuthorization(ctx context.Context, tx *sql.Tx, code, clientID string) error {
	if clientID == WindowsClientID {
		// Clearing the PKCE challenge consumes the code. Keep its hash briefly so
		// the browser can confirm this specific callback reached the Windows app.
		_, err := tx.ExecContext(ctx, "UPDATE client_authorizations SET code_challenge = '', expires_at = ? WHERE code_hash = ?", time.Now().Add(IdentitySetupTTL).Unix(), tokenHash(code))
		return err
	}
	_, err := tx.ExecContext(ctx, "DELETE FROM client_authorizations WHERE code_hash = ?", tokenHash(code))
	return err
}

// WindowsLoginReceived reports whether the app redeemed this browser's one-time code.
func (s *Store) WindowsLoginReceived(ctx context.Context, code string) (bool, error) {
	if len(code) != 43 {
		return false, ErrInvalidAuthorization
	}
	var received bool
	err := s.db.QueryRowContext(ctx, "SELECT code_challenge = '' FROM client_authorizations WHERE code_hash = ? AND client_id = ? AND expires_at > ?", tokenHash(code), WindowsClientID, time.Now().Unix()).Scan(&received)
	if errors.Is(err, sql.ErrNoRows) {
		return false, ErrInvalidAuthorization
	}
	return received, err
}

// issueClientLogin binds a verified device and a fresh login generation in
// the same transaction as enrollment. Only CompleteIdentitySetup calls it.
func issueClientLogin(ctx context.Context, tx *sql.Tx, memberID string, device identity.Device) (ClientLogin, error) {
	now := time.Now().UTC()
	stamp := now.Format(time.RFC3339)
	login := ClientLogin{
		Credential: randomID("chirp_", 32),
		Device:     device,
		ExpiresAt:  min(now.Add(ClientCredentialTTL).Unix(), device.Certificates[len(device.Certificates)-1].NotAfter),
	}
	m := &login.Member
	m.ID, m.LoginID = memberID, randomID("login_", 12)
	m.Enabled, m.CredentialExpiresAt = true, login.ExpiresAt
	m.LastLoginAt, m.UpdatedAt = stamp, stamp
	err := tx.QueryRowContext(ctx, `UPDATE members SET credential_hash=?, login_id=?, room_join_sequence=0,
		credential_expires_at=?, last_login_at=?, updated_at=? WHERE id=? AND enabled=1
		RETURNING display_name,created_at`, tokenHash(login.Credential), m.LoginID, login.ExpiresAt,
		stamp, stamp, memberID).Scan(&m.DisplayName, &m.CreatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return ClientLogin{}, ErrInvalidAuthorization
	}
	if err != nil {
		return ClientLogin{}, err
	}
	if _, err := tx.ExecContext(ctx, "UPDATE registered_devices SET last_login_at=? WHERE member_id=? AND device_key=?", now.Unix(), memberID, device.LeafKey()); err != nil {
		return ClientLogin{}, err
	}
	data, err := json.Marshal(device)
	if err != nil {
		return ClientLogin{}, err
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO member_identities(member_id,account_key,device_identity,login_id)
		VALUES(?,?,?,?) ON CONFLICT(member_id) DO UPDATE SET device_identity=excluded.device_identity, login_id=excluded.login_id`,
		memberID, device.AccountKey, data, m.LoginID)
	if err != nil {
		return ClientLogin{}, err
	}
	return login, nil
}

func (s *Store) RevokeClientCredential(ctx context.Context, credential string) error {
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var id string
	err = tx.QueryRowContext(ctx, "UPDATE members SET login_id = '', credential_expires_at = 0 WHERE credential_hash = ? RETURNING id", tokenHash(credential)).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	return s.commitChange(tx, "member/"+id)
}

func (m Member) ParticipantIdentity() string { return m.ID + "." + m.LoginID }

func ParticipantMemberID(identity string) string {
	memberID, _, _ := strings.Cut(identity, ".")
	return memberID
}

// RevokeParticipant revokes only the matching login generation; stale identities
// cannot revoke a newer login. Room kicks remove a scoped admission instead.
func (s *Store) RevokeParticipant(ctx context.Context, identity string) error {
	memberID, loginID, found := strings.Cut(identity, ".")
	if !found || loginID == "" {
		return nil
	}
	result, err := s.write(ctx, "UPDATE members SET login_id = '', credential_expires_at = 0 WHERE id = ? AND login_id = ?", memberID, loginID)
	return s.notifyAccessRows(result, err, "member/"+memberID)
}
