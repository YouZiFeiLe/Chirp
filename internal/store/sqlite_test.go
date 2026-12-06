package store

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testdb"
)

func TestOpenRejectsUnsupportedAndIncompleteDatabasesWithoutWriting(t *testing.T) {
	for name, ddl := range map[string]string{
		"unrelated":              "CREATE TABLE other(data); INSERT INTO other VALUES('keep')",
		"other application":      "PRAGMA application_id=37",
		"other version marker":   "PRAGMA user_version=1",
		"unversioned":            schemaDDL,
		"previous":               schemaSQL + "PRAGMA user_version=25",
		"future":                 schemaSQL + "PRAGMA user_version=99",
		"missing table":          schemaSQL + "DROP TABLE client_login_resumptions",
		"missing index":          schemaSQL + "DROP INDEX identity_setups_expiry",
		"missing sender":         schemaSQL + "DROP INDEX identity_signals_sender",
		"missing recipient":      schemaSQL + "DROP INDEX identity_signals_recipient",
		"missing trigger":        schemaSQL + "DROP TRIGGER identity_blacklist_no_delete",
		"unknown table":          schemaSQL + "CREATE TABLE extra(data)",
		"unexpected constraint":  strings.Replace(schemaSQL, ", 'chirp-android'", "", 1),
		"missing setting":        schemaSQL + "DELETE FROM registration_settings",
		"missing maintenance":    schemaSQL + "DELETE FROM maintenance_window",
		"missing version policy": schemaSQL + "DELETE FROM client_version_policies WHERE platform='android'",
		"missing default room":   schemaSQL + "DELETE FROM room_settings",
	} {
		t.Run(name, func(t *testing.T) {
			path := testdb.Path(t)
			db, err := sql.Open("sqlite", path)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := db.ExecContext(t.Context(), ddl); err != nil {
				db.Close()
				t.Fatal(err)
			}
			if err := db.Close(); err != nil {
				t.Fatal(err)
			}
			before, err := os.ReadFile(path)
			if err != nil {
				t.Fatal(err)
			}
			if s, err := Open(t.Context(), path); err == nil {
				s.Close()
				t.Fatal("invalid schema accepted")
			}
			after, err := os.ReadFile(path)
			if err != nil || !bytes.Equal(before, after) {
				t.Fatal("rejected database changed", err)
			}
		})
	}
}

func TestSQLiteOpensEscapedDatabasePath(t *testing.T) {
	path := filepath.Join(t.TempDir(), "Chirp 数据 # 100%.db")
	s, err := Open(context.Background(), path)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(string(data), "SQLite format 3\x00") {
		t.Fatal("SQLite initialized a different file")
	}
}

func TestConcurrentInitializationAndRestart(t *testing.T) {
	dsn := testdb.Path(t)
	var group sync.WaitGroup
	for range 6 {
		group.Go(func() {
			s, err := Open(context.Background(), dsn)
			if err != nil {
				t.Error(err)
				return
			}
			defer s.Close()
			var version int
			if err := s.db.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != SchemaVersion {
				t.Errorf("wrong schema version: got %d, error=%v", version, err)
			}
		})
	}
	group.Wait()
}

func TestRegistrationSettingsPreserveExistingDatabaseAndSurviveRestart(t *testing.T) {
	ctx := t.Context()
	db := openTestStore(t)
	request, err := db.RegisterPasskey(ctx, PasskeyAccount{ID: "existing", Nickname: "Oliver", CredentialID: []byte("existing"), CredentialJSON: []byte(`{}`)})
	if err != nil {
		t.Fatal(err)
	}
	path := db.Path()
	if closed, err := db.RegistrationClosed(ctx); err != nil || closed {
		t.Fatalf("registration should initially be open: closed=%t, err=%v", closed, err)
	}
	if err := db.SetRegistrationClosed(ctx, true); err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	restarted, err := Open(ctx, path)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { restarted.Close() })
	if requests, err := restarted.ListRegistrationRequests(ctx); err != nil || len(requests) != 1 || requests[0] != request {
		t.Fatalf("database lost an existing request: %+v, %v", requests, err)
	}
	if closed, err := restarted.RegistrationClosed(ctx); err != nil || !closed {
		t.Fatalf("registration should remain closed after a restart: closed=%t, err=%v", closed, err)
	}
}

func TestCeremonyConcurrentConsumptionAcrossPools(t *testing.T) {
	ctx := context.Background()
	dsn := testdb.Path(t)
	one, err := Open(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer one.Close()
	two, err := Open(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer two.Close()
	if err := one.SavePasskeyCeremony(ctx, "once", "", "login", []byte(`{"challenge":1}`), time.Now().Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	var accepted atomic.Int32
	var group sync.WaitGroup
	for i := range 20 {
		s := []*Store{one, two}[i%2]
		group.Go(func() {
			payload, err := s.ConsumePasskeyCeremony(ctx, "once", "login")
			if err == nil {
				if string(payload) != `{"challenge":1}` {
					t.Error("payload changed")
				}
				accepted.Add(1)
			} else if !errors.Is(err, ErrNotFound) {
				t.Error(err)
			}
		})
	}
	group.Wait()
	if accepted.Load() != 1 {
		t.Fatalf("challenge consumed %d times", accepted.Load())
	}
}

func TestSQLiteCollationsAndIdempotentUpdates(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	member, _ := addTestMember(t, s, "朋友 😀")
	if _, err := s.UpdateMember(ctx, member.ID, member.DisplayName, true); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if err := s.DisableMember(ctx, member.ID); err != nil {
			t.Fatal("idempotent disable failed", err)
		}
	}
	if _, err := s.UpdateMember(ctx, strings.ToUpper(member.ID), "wrong", true); !errors.Is(err, ErrNotFound) {
		t.Fatal("member IDs are not case sensitive", err)
	}
	id := NewPasskeyID()
	account := PasskeyAccount{ID: id, Nickname: "Alice", CredentialID: []byte("case-test"), CredentialJSON: []byte(`{}`)}
	if _, err := s.RegisterPasskey(ctx, account); err != nil {
		t.Fatal(err)
	}
	if err := s.CheckRegistrationName(ctx, "aLiCe"); !errors.Is(err, ErrRegistrationExists) {
		t.Fatal("nickname uniqueness is not case insensitive", err)
	}
	account.ID = NewPasskeyID()
	account.Nickname = "alice"
	account.CredentialID = []byte("different-key")
	if _, err := s.RegisterPasskey(ctx, account); !errors.Is(err, ErrRegistrationExists) {
		t.Fatal("duplicate nickname accepted", err)
	}
}

func TestConcurrentPendingRegistrationLimit(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	register := func(i int) error {
		id := NewPasskeyID()
		_, err := s.RegisterPasskey(ctx, PasskeyAccount{ID: id, Nickname: fmt.Sprintf("Friend%c%c", 'A'+i/26, 'A'+i%26), CredentialID: []byte(fmt.Sprint(i)), CredentialJSON: []byte(`{}`)})
		return err
	}
	for i := range 98 {
		if err := register(i); err != nil {
			t.Fatal(err)
		}
	}
	var accepted atomic.Int32
	var group sync.WaitGroup
	for i := range 12 {
		group.Go(func() {
			err := register(98 + i)
			if err == nil {
				accepted.Add(1)
			} else if !errors.Is(err, ErrRegistrationCapacity) {
				t.Error(err)
			}
		})
	}
	group.Wait()
	if accepted.Load() != 2 {
		t.Fatalf("accepted %d pending requests, want 2", accepted.Load())
	}
}
