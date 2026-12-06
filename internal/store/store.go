// Package store manages Chirp accounts, room access and attachment metadata in SQLite.
package store

import (
	"context"
	"database/sql"
	_ "embed"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"
	"unicode"
	"unicode/utf8"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/sqliteutil"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/telemetry"
)

const SQLiteVersion = "3.54.1"
const SchemaVersion = 26
const DefaultRoomID = "friends"
const DefaultRoomDisplayName = "公开大厅"
const DefaultRoomDescription = "一个房间，几个朋友，随时聊聊。"

var (
	ErrNotFound    = errors.New("not found")
	ErrDefaultRoom = errors.New("the default room cannot be deleted")
	ErrInvalidName = errors.New("display name must contain 1 to 80 characters without control characters")
)

//go:embed schema.sql
var schemaDDL string

var schemaSQL = schemaDDL + fmt.Sprintf("\nPRAGMA user_version=%d;\n", SchemaVersion)

type Store struct {
	db         *sql.DB
	path       string
	changes    Changes
	checkpoint atomic.Pointer[CheckpointStats]
	writerWait telemetry.Latency
}

type Member struct {
	IsAdmin             bool   `json:"is_admin,omitempty"`
	ID                  string `json:"id"`
	DisplayName         string `json:"display_name"`
	Enabled             bool   `json:"enabled"`
	CreatedAt           string `json:"created_at"`
	UpdatedAt           string `json:"updated_at"`
	LastLoginAt         string `json:"last_login_at,omitempty"`
	LoginID             string `json:"-"`
	CredentialExpiresAt int64  `json:"credential_expires_at,omitempty"`
	JoinSequence        int64  `json:"-"`
}

type RoomConfig struct {
	RoomID           string `json:"room_id"`
	DisplayName      string `json:"display_name"`
	Description      string `json:"description"`
	PasswordRequired bool   `json:"password_required"`
	IsDefault        bool   `json:"is_default"`
}

type Engine struct {
	Version string `json:"sqlite_version"`
}

// Open accepts a filesystem path only, so callers cannot disable locking or
// connection pragmas through URI parameters. All containers must share the
// entire directory on a single host's local filesystem, including WAL and SHM.
func Open(ctx context.Context, path string) (*Store, error) {
	if strings.TrimSpace(path) == "" || path == ":memory:" || strings.HasPrefix(path, "file:") || strings.ContainsRune(path, '\x00') {
		return nil, errors.New("a local SQLite database file path is required")
	}
	path, err := filepath.Abs(path)
	if err != nil {
		return nil, err
	}
	if err = os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return nil, err
	}
	// Pre-create privately; the application runs as UID 65532.
	file, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	if err = file.Close(); err != nil {
		return nil, err
	}
	params := url.Values{
		"_pragma": {"busy_timeout(10000)", "foreign_keys(ON)", "synchronous(FULL)", fmt.Sprintf("journal_size_limit(%d)", walRetentionBytes)},
		"_txlock": {"immediate"},
		"cache":   {"private"},
	}
	// The authority makes URL.String prefix Windows drive paths with a slash.
	u := url.URL{Scheme: "file", Host: "localhost", Path: filepath.ToSlash(path), RawQuery: params.Encode()}
	db, err := sql.Open("sqlite", u.String())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(4)
	db.SetMaxIdleConns(4)
	if err := sqliteutil.Initialize(ctx, db, schemaSQL, checkSettings); err != nil {
		db.Close()
		return nil, fmt.Errorf("open business database: %w", err)
	}
	return &Store{db: db, path: path}, nil
}

func (s *Store) Close() error                   { return s.db.Close() }
func (s *Store) Ping(ctx context.Context) error { return s.db.PingContext(ctx) }

// Path identifies the database file so other local storage cannot reclaim it.
func (s *Store) Path() string { return s.path }

func (s *Store) Engine(ctx context.Context) (Engine, error) {
	var e Engine
	err := s.db.QueryRowContext(ctx, "SELECT sqlite_version()").Scan(&e.Version)
	return e, err
}

func (s *Store) beginWrite(ctx context.Context) (*sql.Tx, error) {
	// The driver uses BEGIN IMMEDIATE on every connection, waiting up to 10s
	// for other processes. No read snapshot is taken before the writer lock.
	defer s.writerWait.ObserveSince(time.Now())
	return s.db.BeginTx(ctx, nil)
}

func (s *Store) write(ctx context.Context, query string, args ...any) (sql.Result, error) {
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	result, err := tx.ExecContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	if err = tx.Commit(); err != nil {
		return nil, err
	}
	return result, nil
}

func (s *Store) MemberByCredential(ctx context.Context, token string) (Member, error) {
	var m Member
	err := s.db.QueryRowContext(ctx, "SELECT id, display_name, enabled, created_at, updated_at, login_id, credential_expires_at, last_login_at, room_join_sequence FROM members WHERE credential_hash = ? AND (credential_expires_at > ? OR enabled = 0)", tokenHash(token), time.Now().Unix()).Scan(&m.ID, &m.DisplayName, &m.Enabled, &m.CreatedAt, &m.UpdatedAt, &m.LoginID, &m.CredentialExpiresAt, &m.LastLoginAt, &m.JoinSequence)
	if errors.Is(err, sql.ErrNoRows) {
		return m, ErrNotFound
	}
	return m, err
}

func (s *Store) ListMembers(ctx context.Context) ([]Member, error) {
	rows, err := s.db.QueryContext(ctx, "SELECT id, display_name, enabled, created_at, updated_at, last_login_at, login_id, credential_expires_at, is_admin FROM members ORDER BY created_at, id")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	members := []Member{}
	for rows.Next() {
		var m Member
		if err := rows.Scan(&m.ID, &m.DisplayName, &m.Enabled, &m.CreatedAt, &m.UpdatedAt, &m.LastLoginAt, &m.LoginID, &m.CredentialExpiresAt, &m.IsAdmin); err != nil {
			return nil, err
		}
		members = append(members, m)
	}
	return members, rows.Err()
}

func (s *Store) DisableMember(ctx context.Context, id string) error {
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = blacklistAccount(ctx, tx, id); err != nil {
		return err
	}
	return s.commitChange(tx, "member/"+id)
}

func validName(name string) bool {
	return name != "" && utf8.ValidString(name) && utf8.RuneCountInString(name) <= 80 && !strings.ContainsFunc(name, unicode.IsControl)
}

func (s *Store) UpdateMember(ctx context.Context, id, name string, enabled bool) (Member, error) {
	name = strings.TrimSpace(name)
	if !validName(name) {
		return Member{}, ErrInvalidName
	}
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return Member{}, err
	}
	defer tx.Rollback()
	scope := ""
	if enabled {
		if err := accountAllowed(ctx, tx, id); errors.Is(err, ErrNotApproved) {
			return Member{}, ErrNotFound
		} else if err != nil {
			return Member{}, err
		}
	} else {
		if err := blacklistAccount(ctx, tx, id); err != nil {
			return Member{}, err
		}
		scope = "member/" + id
	}

	var m Member
	err = tx.QueryRowContext(ctx, `UPDATE members SET display_name=?, profile_revision=profile_revision+1, updated_at=?
		WHERE id=? RETURNING id, display_name, enabled, created_at, updated_at, is_admin`,
		name, time.Now().UTC().Format(time.RFC3339), id).Scan(&m.ID, &m.DisplayName, &m.Enabled, &m.CreatedAt, &m.UpdatedAt, &m.IsAdmin)
	if err != nil {
		return Member{}, err
	}
	if err := s.commitChange(tx, scope); err != nil {
		return Member{}, err
	}
	return m, nil
}

func (s *Store) DeleteMember(ctx context.Context, id string) error {
	tx, err := s.beginWrite(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err = blacklistAccount(ctx, tx, id); err != nil {
		return err
	}
	// Retain only the public WebAuthn verification material so a valid old
	// passkey receives an explicit ban result after account deletion.
	if _, err = tx.ExecContext(ctx, "INSERT OR REPLACE INTO retired_passkeys(credential_id,account_id,nickname,credential_json,status) SELECT c.id,a.id,a.nickname,c.credential_json,'blacklisted' FROM passkey_accounts a JOIN passkey_credentials c ON c.account_id=a.id WHERE a.member_id=?", id); err != nil {
		return err
	}
	result, err := tx.ExecContext(ctx, "DELETE FROM members WHERE id = ?", id)
	if err := changed(result, err); err != nil {
		return err
	}
	return s.commitChange(tx, "member/"+id)
}

func changed(result sql.Result, err error) error {
	if err != nil {
		return err
	}
	n, err := result.RowsAffected()
	if err == nil && n == 0 {
		return ErrNotFound
	}
	return err
}
