package authorization

import (
	"bytes"
	"crypto/ed25519"
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

func seedHistory(t testing.TB, s *Server, account Account) {
	t.Helper()
	now := s.now
	defer func() { s.now = now }()
	for _, record := range account.Records {
		s.now = func() time.Time { return time.Unix(record.AcceptedAt, 0) }
		if status := appendStatus(t, s, record.Event); status != 204 {
			t.Fatalf("append version %d: HTTP %d", record.Event.Version, status)
		}
	}
}

func openAuthority(t testing.TB, path string) *Server {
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

func TestConcurrentFirstOpens(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "authority.db")
	key := ed25519.NewKeyFromSeed(make([]byte, ed25519.SeedSize))
	start := make(chan struct{})
	done := make(chan error, 4)
	for range cap(done) {
		go func() {
			<-start
			s, err := Open(path, testOrigin, key)
			if err == nil {
				err = s.Close()
			}
			done <- err
		}()
	}
	close(start)
	for range cap(done) {
		if err := <-done; err != nil {
			t.Error(err)
		}
	}
}

func TestReopenPreservesSignedRecordsAndReceipts(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "authority #.db")
	s := openAuthority(t, path)
	a, owner, child := historyFixture(t)
	state, err := replay(a)
	if err != nil {
		t.Fatal(err)
	}
	revoke := signedEvent(state, owner, "revoke", child.Device.LeafKey(), nil)
	a.Records = append(a.Records, Record{Event: revoke, AcceptedAt: time.Now().Unix()})
	seedHistory(t, s, a)
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	again := openAuthority(t, path)
	if appendStatus(t, again, revoke) != 204 {
		t.Fatal("idempotent retry after reopening failed")
	}
	stored, err := again.account(t.Context(), a.Root)
	if err != nil || !reflect.DeepEqual(stored, a) {
		t.Fatal("committed history changed", err)
	}
	if revoked, err := again.DeviceRevoked(t.Context(), a.Root, child.Device.LeafKey()); err != nil || !revoked {
		t.Fatal("lost revocation", err)
	}
}

func TestUnsupportedSchemaLeavesDatabaseUntouched(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct{ name, ddl string }{
		{"unversioned", "CREATE TABLE authorization_accounts(root TEXT PRIMARY KEY, document BLOB NOT NULL); INSERT INTO authorization_accounts VALUES('owner', x'01')"},
		{"orphaned sequence", "CREATE TABLE unused(n INTEGER PRIMARY KEY AUTOINCREMENT); DROP TABLE unused"},
		{"foreign application", "PRAGMA application_id=42"},
		{"previous version", "PRAGMA user_version=1"},
		{"future version", "PRAGMA user_version=3"},
		{"missing tables", "PRAGMA user_version=2"},
		{"missing records", schemaSQL + "DROP TABLE authorization_records"},
		{"wrong primary key", strings.Replace(schemaSQL, "KEY(root, version)", "KEY(root)", 1)},
		{"unexpected objects", schemaSQL + "CREATE TABLE extra(n)"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "auth.db")
			db, err := sql.Open("sqlite", path)
			if err != nil {
				t.Fatal(err)
			}
			if _, err = db.ExecContext(t.Context(), tc.ddl); err != nil {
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
			if s, err := Open(path, testOrigin, ed25519.NewKeyFromSeed(make([]byte, 32))); err == nil {
				s.Close()
				t.Fatal("unsupported layout accepted")
			}
			after, err := os.ReadFile(path)
			if err != nil || !bytes.Equal(before, after) {
				t.Fatal("rejected database was modified", err)
			}
		})
	}
}

func TestEmptyAccountCannotSignOrRestartHistory(t *testing.T) {
	t.Parallel()
	s := openAuthority(t, filepath.Join(t.TempDir(), "auth.db"))
	owner := testidentity.New(t.Name())
	root := owner.Device.AccountKey
	if _, err := s.db.ExecContext(t.Context(), insertHead, root); err != nil {
		t.Fatal(err)
	}
	request := SnapshotRequest{Origin: testOrigin, Nonce: identity.Hash([]byte("challenge")), Roots: []string{root}}
	snapshotResponse(t, s, request, nil, 503)
	if appendStatus(t, s, signedEvent(emptyState(root), owner, "enroll", "", nil)) != 503 {
		t.Fatal("empty committed history was treated as a new account")
	}
}

func TestCapacityUsesVerifiedHistorySize(t *testing.T) {
	s := openAuthority(t, filepath.Join(t.TempDir(), "capacity.db"))
	defer s.Close()
	account, _, _ := historyFixture(t)
	seedHistory(t, s, account)
	data, err := json.Marshal(account)
	if err != nil {
		t.Fatal(err)
	}
	stats, err := s.RuntimeStats(t.Context())
	if err != nil || stats.Accounts != 1 || stats.Records != int64(len(account.Records)) || stats.Bytes != int64(len(data)) || stats.NearByteLimit != 0 {
		t.Fatal(stats, err)
	}
	if _, err = s.db.Exec("UPDATE authorization_accounts SET account_bytes=?", maxOrdinaryBytes); err != nil {
		t.Fatal(err)
	}
	stats, err = s.RuntimeStats(t.Context())
	if err != nil || stats.NearByteLimit != 1 || stats.NearVersionLimit != 0 {
		t.Fatal(stats, err)
	}
	if _, err = s.account(t.Context(), account.Root); err == nil {
		t.Fatal("mismatched byte summary accepted")
	}
}

func TestCacheRechecksExternalCommitsAndFailedWrites(t *testing.T) {
	t.Parallel()
	a, owner, child := historyFixture(t)
	path := filepath.Join(t.TempDir(), "auth.db")
	s := openAuthority(t, path)
	seedHistory(t, s, a)
	other := openAuthority(t, path)
	external := other.db
	if revoked, err := s.DeviceRevoked(t.Context(), a.Root, child.Device.LeafKey()); err != nil || revoked {
		t.Fatal(revoked, err)
	}
	state, err := replay(a)
	if err != nil {
		t.Fatal(err)
	}
	revoke := signedEvent(state, owner, "revoke", child.Device.LeafKey(), nil)
	// A failing second statement must roll back the new record and the writer's in-memory state.
	if _, err = external.Exec("CREATE TRIGGER deny_head BEFORE UPDATE ON authorization_accounts BEGIN SELECT RAISE(ABORT,'test write failure'); END"); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if appendStatus(t, s, revoke) != 503 {
			t.Fatal("failed transaction acknowledged")
		}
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
}
