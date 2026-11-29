package authorization

import (
	"bytes"
	"crypto/ed25519"
	"database/sql"
	"encoding/json"
	"path/filepath"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

func legacyDatabase(t testing.TB, path string, accounts ...Account) *sql.DB {
	t.Helper()
	db, err := openDatabase(path, true)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec(blobTable); err != nil {
		t.Fatal(err)
	}
	for _, a := range accounts {
		data, err := json.Marshal(a)
		if err != nil {
			t.Fatal(err)
		}
		if _, err = db.Exec("INSERT INTO authorization_accounts VALUES(?,?)", a.Root, data); err != nil {
			t.Fatal(err)
		}
	}
	return db
}

func openAuthority(t *testing.T, path string) *Server {
	t.Helper()
	s, err := Open(path, testOrigin, ed25519.NewKeyFromSeed(make([]byte, 32)))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

func historyFixture(t *testing.T) (Account, testidentity.Client, testidentity.Client) {
	t.Helper()
	owner := testidentity.New(t.Name())
	child := testidentity.Child(owner, "reader", true)
	h := Account{Root: owner.Device.AccountKey}
	state := emptyState(h.Root)
	now := time.Now()
	add := func(e Event) {
		t.Helper()
		if err := state.Apply(e, now); err != nil {
			t.Fatal(err)
		}
		h.Records = append(h.Records, Record{e, now.Unix()})
	}
	add(signedEvent(state, owner, "enroll", "", nil))
	add(signedEvent(state, child, "enroll", "", nil))
	social := identity.SocialEvent{Origin: testOrigin, AccountID: "owner", Version: 1, Operation: "friend", FriendID: "private friend", FriendKey: child.Device.AccountKey, Signer: child.Device}
	social.Signature = identity.Sign(child.Key, social.Message())
	add(signedEvent(state, child, "social", "", &social))
	return h, owner, child
}

func TestOldDatabaseRoundTripPreservesCommittedHistory(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	path := filepath.Join(t.TempDir(), "authority ?#.db")
	a, owner, child := historyFixture(t)
	legacy := legacyDatabase(t, path, a)
	defer legacy.Close()
	s := openAuthority(t, path)
	var doc []byte
	if err := legacy.QueryRow("SELECT document FROM authorization_accounts WHERE root=?", a.Root).Scan(&doc); err == nil {
		t.Fatal("old binary could read a stale legacy document")
	}
	current, err := s.account(ctx, a.Root)
	if err != nil {
		t.Fatal(err)
	}
	check := func(want, got Account) {
		t.Helper()
		w, _ := json.Marshal(want)
		g, _ := json.Marshal(got)
		if !bytes.Equal(w, g) {
			t.Fatal("record, ordering, signature, social body or acceptance time changed")
		}
	}
	check(a, current)
	state, err := Replay(testOrigin, current)
	if err != nil {
		t.Fatal(err)
	}
	revoke := signedEvent(state, owner, "revoke", child.Device.LeafKey(), nil)
	if appendStatus(t, s, revoke) != 204 {
		t.Fatal("revocation after upgrade")
	}
	current, err = s.account(ctx, a.Root)
	if err != nil {
		t.Fatal(err)
	}
	if err = s.Close(); err != nil {
		t.Fatal(err)
	}
	if err = ConvertDatabase(ctx, path, "https://wrong.test", true); err == nil {
		t.Fatal("wrong origin rollback succeeded")
	}
	if err = ConvertDatabase(ctx, path, testOrigin, true); err != nil {
		t.Fatal(err)
	}
	if err = ConvertDatabase(ctx, path, testOrigin, true); err != nil {
		t.Fatal(err)
	}
	if err = legacy.QueryRow("SELECT document FROM authorization_accounts WHERE root=?", a.Root).Scan(&doc); err != nil {
		t.Fatal(err)
	}
	var rolled Account
	if err = json.Unmarshal(doc, &rolled); err != nil {
		t.Fatal(err)
	}
	check(current, rolled)
	rolledState, err := Replay(testOrigin, rolled)
	if err != nil || !rolledState.Revoked[child.Device.LeafKey()] || len(rolledState.Social) != 1 {
		t.Fatal("rollback lost revocation or accepted social history", err)
	}
	again := openAuthority(t, path)
	if appendStatus(t, again, revoke) != 204 {
		t.Fatal("retry after rollback and upgrade")
	}
	after, err := again.account(ctx, a.Root)
	if err != nil {
		t.Fatal(err)
	}
	check(rolled, after)
}

func TestMigrationRejectsDamagedHistoryAtomically(t *testing.T) {
	t.Parallel()
	a, _, _ := historyFixture(t)
	bad := a
	bad.Root = identity.Hash([]byte("second account"))
	path := filepath.Join(t.TempDir(), "auth.db")
	db := legacyDatabase(t, path, a, bad)
	defer db.Close()
	if s, err := Open(path, testOrigin, ed25519.NewKeyFromSeed(make([]byte, 32))); err == nil {
		s.Close()
		t.Fatal("invalid history migrated")
	}
	var version, count int
	if err := db.QueryRow("PRAGMA user_version").Scan(&version); err != nil || version != 0 {
		t.Fatalf("version %d: %v", version, err)
	}
	if err := db.QueryRow("SELECT count(document) FROM authorization_accounts").Scan(&count); err != nil || count != 2 {
		t.Fatalf("legacy records %d: %v", count, err)
	}
	if err := db.QueryRow("SELECT count(*) FROM sqlite_schema WHERE name IN ('authorization_records','authorization_legacy')").Scan(&count); err != nil || count != 0 {
		t.Fatalf("partial schema %d: %v", count, err)
	}
}

func TestCacheRechecksExternalCommitsAndFailedWrites(t *testing.T) {
	t.Parallel()
	a, owner, child := historyFixture(t)
	path := filepath.Join(t.TempDir(), "auth.db")
	external := legacyDatabase(t, path, a)
	defer external.Close()
	s := openAuthority(t, path)
	other := openAuthority(t, path)
	if revoked, err := s.DeviceRevoked(t.Context(), a.Root, child.Device.LeafKey()); err != nil || revoked {
		t.Fatal(revoked, err)
	}
	state, err := Replay(testOrigin, a)
	if err != nil {
		t.Fatal(err)
	}
	revoke := signedEvent(state, owner, "revoke", child.Device.LeafKey(), nil)
	// A failing second statement must roll back the new record and the writer's in-memory state.
	if _, err = external.Exec("CREATE TRIGGER deny_head BEFORE UPDATE ON authorization_accounts BEGIN SELECT RAISE(ABORT,'test write failure'); END"); err != nil {
		t.Fatal(err)
	}
	if appendStatus(t, s, revoke) != 503 || appendStatus(t, s, revoke) != 503 {
		t.Fatal("failed transaction acknowledged")
	}
	if revoked, err := s.DeviceRevoked(t.Context(), a.Root, child.Device.LeafKey()); err != nil || revoked {
		t.Fatal("uncommitted revocation", err)
	}
	if _, err = external.Exec("DROP TRIGGER deny_head"); err != nil {
		t.Fatal(err)
	}
	if appendStatus(t, other, revoke) != 204 {
		t.Fatal("independent writer failed")
	}
	if revoked, err := s.DeviceRevoked(t.Context(), a.Root, child.Device.LeafKey()); err != nil || !revoked {
		t.Fatal("missed independent revocation", err)
	}
	// Damage a historic acceptance time without changing its event hash or the stored head.
	if _, err = external.Exec("UPDATE authorization_records SET record=CAST(json_set(record,'$.accepted_at',json_extract(record,'$.accepted_at')+1) AS BLOB) WHERE root=? AND version=4", a.Root); err != nil {
		t.Fatal(err)
	}
	if _, err = s.DeviceRevoked(t.Context(), a.Root, child.Device.LeafKey()); err == nil {
		t.Fatal("cached authority survived damaged history")
	}
	if appendStatus(t, other, revoke) != 503 {
		t.Fatal("idempotent path accepted damaged history")
	}
	if err = ConvertDatabase(t.Context(), path, testOrigin, true); err == nil {
		t.Fatal("rollback exported damaged history")
	}
}

func TestConversionPreservesUnrecognizedLegacyColumns(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "auth.db")
	db := legacyDatabase(t, path)
	defer db.Close()
	if _, err := db.Exec("ALTER TABLE authorization_accounts ADD COLUMN audit_note TEXT"); err != nil {
		t.Fatal(err)
	}
	if err := ConvertDatabase(t.Context(), path, testOrigin, false); err == nil {
		t.Fatal("overwrote a customized legacy layout")
	}
	if _, err := db.Exec("SELECT document,audit_note FROM authorization_accounts LIMIT 0"); err != nil {
		t.Fatal(err)
	}
}
