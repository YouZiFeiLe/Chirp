package store

import (
	"context"
	"errors"
	"os"
	"strings"
	"testing"
	"time"
)

func TestPruneExpiredKeepsLiveRecordsAndAdmissionSequence(t *testing.T) {
	s := openTestStore(t)
	ctx := t.Context()
	exec := func(query string, args ...any) {
		t.Helper()
		if _, err := s.db.ExecContext(ctx, query, args...); err != nil {
			t.Fatal(err)
		}
	}
	now := time.Now().Unix()
	expires := []int64{now, now + 3600}
	var members []Member
	var admissions []RoomAdmission
	for i, name := range []string{"expired", "current"} {
		m, _, err := s.AddMember(ctx, name)
		if err != nil {
			t.Fatal(err)
		}
		a, err := s.JoinRoom(ctx, m, DefaultRoomID, 1, 0)
		if err != nil {
			t.Fatal(err)
		}
		members = append(members, m)
		admissions = append(admissions, a)
		hash := tokenHash(name)
		exec("INSERT INTO passkey_accounts(id,nickname,request_id,member_id,created_at) VALUES(?,?,?,?,?)", name, name, name, m.ID, "")
		exec("INSERT INTO passkey_ceremonies VALUES(?, 'login', x'01', ?)", hash, expires[i])
		exec("INSERT INTO passkey_sessions VALUES(?,?,?)", hash, name, expires[i])
		exec("INSERT INTO client_authorizations VALUES(?,?,'chirp-windows','',?)", tokenHash(strings.Repeat(name[:1], 43)), m.ID, expires[i])
		exec("INSERT INTO identity_setups(token_hash,member_id,client_id,origin,code_challenge,expires_at,completed) VALUES(?,?,'chirp-apple','https://example.com','pkce',?,1)", hash, m.ID, expires[i])
		exec("INSERT INTO identity_signals(sender,recipient,document,expires_at) VALUES(?,?,x'01',?)", m.ID, m.ID, expires[i])
		exec("UPDATE room_admissions SET expires_at=? WHERE member_id=?", expires[i], m.ID)
	}
	exec("INSERT INTO client_login_resumptions VALUES(?,?,?,'https://example.com','ios','old-challenge',?)", members[1].ID, tokenHash("handle"), members[1].LoginID, now)
	exec("INSERT INTO identity_blacklist(kind,subject,account_id,account_key,username,created_at) VALUES('device','denied','owner','root','name',?)", now)
	if ok, err := s.AdmissionAllowed(ctx, DefaultRoomID, admissions[0].Identity()); err != nil || ok {
		t.Fatal("expired admission already usable before cleanup", ok, err)
	}
	if more, err := s.pruneExpired(ctx); err != nil || more {
		t.Fatal("small cleanup failed", more, err)
	}
	for _, table := range []string{"passkey_ceremonies", "passkey_sessions", "client_authorizations", "identity_setups", "identity_signals", "room_admissions"} {
		var count int
		var expiry int64
		if err := s.db.QueryRowContext(ctx, "SELECT count(*), max(expires_at) FROM "+table).Scan(&count, &expiry); err != nil || count != 1 || expiry != expires[1] {
			t.Fatalf("%s retained rows=%d expiry=%d err=%v", table, count, expiry, err)
		}
	}
	if got, err := s.WindowsLoginReceived(ctx, strings.Repeat("c", 43)); err != nil || !got {
		t.Fatal("live Windows redemption receipt lost", got, err)
	}
	for _, table := range []string{"identity_blacklist", "client_login_resumptions"} {
		var count int
		if err := s.db.QueryRowContext(ctx, "SELECT count(*) FROM "+table).Scan(&count); err != nil || count != 1 {
			t.Fatal("durable record lost", table, count, err)
		}
	}
	if _, err := s.ConsumePasskeyCeremony(ctx, "expired", "login"); !errors.Is(err, ErrNotFound) {
		t.Fatal(err)
	}
	if _, err := s.ConsumePasskeyCeremony(ctx, "current", "login"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.ConsumePasskeyCeremony(ctx, "current", "login"); !errors.Is(err, ErrNotFound) {
		t.Fatal("replayed ceremony", err)
	}
	if err := s.TouchAdmission(ctx, DefaultRoomID, admissions[0].Identity()); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("expired admission renewed", err)
	}
	if _, err := s.JoinRoom(ctx, members[0], DefaultRoomID, 1, 0); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("old join sequence reused", err)
	}
	if _, err := s.JoinRoom(ctx, members[0], DefaultRoomID, 2, 0); err != nil {
		t.Fatal("fresh join failed", err)
	}
	if ok, err := s.AdmissionAllowed(ctx, DefaultRoomID, admissions[1].Identity()); err != nil || !ok {
		t.Fatal("valid admission lost", err)
	}
	assertSQLiteIntegrity(t, s)
}

func TestPruneExpiredBatchesRollbackAndRetry(t *testing.T) {
	s := openTestStore(t)
	ctx := t.Context()
	m, _, err := s.AddMember(ctx, "member")
	if err != nil {
		t.Fatal(err)
	}
	if _, err = s.db.ExecContext(ctx, `WITH RECURSIVE ids(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM ids WHERE i<?)
		INSERT INTO passkey_ceremonies SELECT randomblob(32),'login',x'01',1 FROM ids`, expiryBatchSize+1); err != nil {
		t.Fatal(err)
	}
	if _, err = s.db.ExecContext(ctx, "INSERT INTO identity_signals(sender,recipient,document,expires_at) VALUES(?,?,x'01',1)", m.ID, m.ID); err != nil {
		t.Fatal(err)
	}
	if _, err = s.db.ExecContext(ctx, "CREATE TRIGGER fail_cleanup BEFORE DELETE ON identity_signals BEGIN SELECT RAISE(ABORT,'retry'); END"); err != nil {
		t.Fatal(err)
	}
	count := func(want int) {
		t.Helper()
		var got int
		if err := s.db.QueryRowContext(ctx, "SELECT count(*) FROM passkey_ceremonies").Scan(&got); err != nil || got != want {
			t.Fatalf("count=%d want=%d: %v", got, want, err)
		}
	}
	if _, err := s.pruneExpired(ctx); err == nil {
		t.Fatal("partial cleanup accepted")
	}
	count(expiryBatchSize + 1)
	if _, err = s.db.ExecContext(ctx, "DROP TRIGGER fail_cleanup"); err != nil {
		t.Fatal(err)
	}
	if more, err := s.pruneExpired(ctx); err != nil || !more {
		t.Fatal("expected bounded backlog", more, err)
	}
	count(1)
	if more, err := s.pruneExpired(ctx); err != nil || more {
		t.Fatal("backlog did not drain", more, err)
	}
	count(0)
}

func TestPassiveCheckpointPreservesReaderAndReclaimsReusedWAL(t *testing.T) {
	s := openTestStore(t)
	ctx := t.Context()
	if _, err := s.db.ExecContext(ctx, "CREATE TABLE checkpoint_fixture(payload BLOB)"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.maintainSQLite(ctx); err != nil {
		t.Fatal(err)
	}
	reader, err := s.db.Conn(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	if _, err := reader.ExecContext(ctx, "BEGIN DEFERRED"); err != nil {
		t.Fatal(err)
	}
	defer reader.ExecContext(context.Background(), "ROLLBACK")
	checkReader := func() {
		t.Helper()
		var count int
		if err := reader.QueryRowContext(ctx, "SELECT COUNT(*) FROM checkpoint_fixture").Scan(&count); err != nil || count != 0 {
			t.Fatal("old read snapshot was disturbed", count, err)
		}
	}
	checkReader()
	if _, err = s.db.ExecContext(ctx, "INSERT INTO checkpoint_fixture VALUES(zeroblob(?))", walRetentionBytes+(1<<20)); err != nil {
		t.Fatal(err)
	}
	stats, err := s.maintainSQLite(ctx)
	if err != nil || stats.frames <= stats.checkpointed {
		t.Fatal("expected pending frames under live reader", stats, err)
	}
	checkReader()
	walSize := func() int64 {
		t.Helper()
		info, err := os.Stat(s.Path() + "-wal")
		if err != nil {
			t.Fatal(err)
		}
		return info.Size()
	}
	before := walSize()
	if before <= walRetentionBytes {
		t.Fatal("expected live WAL above retained size", before)
	}
	if _, err := reader.ExecContext(ctx, "COMMIT"); err != nil {
		t.Fatal(err)
	}
	stats, err = s.maintainSQLite(ctx)
	if err != nil || stats.busy != 0 || stats.checkpointed != stats.frames {
		t.Fatal("checkpoint did not catch up", stats, err)
	}
	if _, err = s.db.ExecContext(ctx, "INSERT INTO checkpoint_fixture VALUES(x'01')"); err != nil {
		t.Fatal(err)
	}
	after := walSize()
	if after > walRetentionBytes {
		t.Fatal("idle WAL allocation not reclaimed on reuse", after)
	}
	t.Logf("released read snapshot: checkpointed %d frames, WAL %d -> %d bytes after reuse", stats.frames, before, after)
	assertSQLiteIntegrity(t, s)
}

func TestExpiryIndexesInstalledWhenReopeningExistingSchema(t *testing.T) {
	s := openTestStore(t)
	ctx := t.Context()
	tables := []string{"identity_setups", "identity_signals", "room_admissions"}
	for _, table := range tables {
		if _, err := s.db.ExecContext(ctx, "DROP INDEX "+table+"_expiry"); err != nil {
			t.Fatal(err)
		}
	}
	m, token, err := s.AddMember(ctx, "Existing member")
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	upgraded, err := Open(ctx, s.Path())
	if err != nil {
		t.Fatal(err)
	}
	defer upgraded.Close()
	for _, table := range tables {
		var id, parent, unused int
		var detail string
		query := "EXPLAIN QUERY PLAN SELECT rowid FROM " + table + " WHERE expires_at<=? ORDER BY expires_at LIMIT ?"
		if err := upgraded.db.QueryRowContext(ctx, query, time.Now().Unix(), expiryBatchSize).Scan(&id, &parent, &unused, &detail); err != nil || !strings.Contains(detail, "COVERING INDEX "+table+"_expiry") {
			t.Fatalf("%s expiry query plan: %s, %v", table, detail, err)
		}
	}
	if loaded, err := upgraded.MemberByCredential(ctx, token); err != nil || loaded.LoginID != m.LoginID {
		t.Fatal("upgrading expired the original credential", err)
	}
}

func TestCleanupAndConcurrentReplacementAdmission(t *testing.T) {
	s := openTestStore(t)
	ctx := t.Context()
	other, err := Open(ctx, s.Path())
	if err != nil {
		t.Fatal(err)
	}
	defer other.Close()
	m, _, err := s.AddMember(ctx, "Concurrent join")
	if err != nil {
		t.Fatal(err)
	}
	old, err := s.JoinRoom(ctx, m, DefaultRoomID, 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.db.ExecContext(ctx, "UPDATE room_admissions SET expires_at=1 WHERE member_id=?", m.ID); err != nil {
		t.Fatal(err)
	}
	pruned := make(chan error, 1)
	go func() {
		_, err := s.pruneExpired(ctx)
		pruned <- err
	}()
	next, err := other.JoinRoom(ctx, m, DefaultRoomID, 2, 0)
	cleanupErr := <-pruned
	if err != nil || cleanupErr != nil {
		t.Fatal(err, cleanupErr)
	}
	if ok, err := s.AdmissionAllowed(ctx, DefaultRoomID, old.Identity()); err != nil || ok {
		t.Fatal("previous entry accepted", err)
	}
	if ok, err := s.AdmissionAllowed(ctx, DefaultRoomID, next.Identity()); err != nil || !ok {
		t.Fatal("replacement entry lost", err)
	}
}
