package store

import (
	"errors"
	"strings"
	"testing"
	"time"
)

func operationAdminSession(t *testing.T, db *Store) string {
	t.Helper()
	account, registration := administratorRegistration(t, db, "Operator")
	if _, err := db.BootstrapAdministrator(t.Context(), registration.RequestID); err != nil {
		t.Fatal(err)
	}
	session := randomID("", 32)
	if _, err := db.FinishPasskeyLogin(t.Context(), account, account.CredentialJSON, session, time.Now().Add(time.Hour)); err != nil {
		t.Fatal(err)
	}
	return session
}

func TestRevocationAndCleanupRecordCommitTogether(t *testing.T) {
	db := openTestStore(t)
	admin := operationAdminSession(t, db)
	ctx := t.Context()
	m, _ := addTestMember(t, db, "Alice")
	entry, err := db.JoinRoom(ctx, m, DefaultRoomID, 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = db.db.ExecContext(ctx, `CREATE TRIGGER simulate_queue_failure BEFORE INSERT ON admin_operation_entries
        BEGIN SELECT RAISE(ABORT,'queue unavailable'); END`); err != nil {
		t.Fatal(err)
	}
	if _, err = db.RevokeAndTrack(ctx, "expired", RemoveParticipant, DefaultRoomID, entry.Identity()); !errors.Is(err, ErrAdminSession) {
		t.Fatal("mutation did not recheck administrator", err)
	}
	if _, err = db.RevokeAndTrack(ctx, admin, RemoveParticipant, DefaultRoomID, entry.Identity()); err == nil || !strings.Contains(err.Error(), "queue unavailable") {
		t.Fatal("expected cleanup insertion failure", err)
	}
	if ok, err := db.AdmissionAllowed(ctx, DefaultRoomID, entry.Identity()); err != nil || !ok {
		t.Fatal("lost entry after rollback", err)
	}
	if ops, err := db.AdminOperations(ctx); err != nil || len(ops) != 0 {
		t.Fatal("reported an uncommitted change", ops, err)
	}
}

func TestCleanupProgressBackoffExpiryAndManualRetry(t *testing.T) {
	db := openTestStore(t)
	admin := operationAdminSession(t, db)
	ctx := t.Context()
	m, _ := addTestMember(t, db, "Alice")
	entry, err := db.JoinRoom(ctx, m, DefaultRoomID, 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	op, err := db.RevokeAndTrack(ctx, admin, RemoveParticipant, DefaultRoomID, entry.Identity())
	if err != nil || !op.DatabaseCommitted || op.GroupDone || op.MediaDone || op.ExpiresAt-op.CreatedAt != 86400 {
		t.Fatal(op, err)
	}
	if _, err = db.RetryAdminOperation(ctx, admin, op.ID); !errors.Is(err, ErrOperationNotRetryable) {
		t.Fatal("retried a running operation", err)
	}
	for i := 1; i <= 5; i++ {
		current, targets, err := db.NextAdminCleanup(ctx)
		if err != nil || len(targets) != 1 || targets[0].Identity != entry.Identity() || targets[0].GroupDone != (i > 1) || targets[0].MediaDone {
			t.Fatal(current, targets, err)
		}
		targets[0].GroupDone = true
		if err = db.FinishAdminCleanup(ctx, current, targets); err != nil {
			t.Fatal(err)
		}
		if err = db.FinishAdminCleanup(ctx, current, targets); err == nil {
			t.Fatal("accepted stale progress")
		}
		progress, err := db.AdminOperation(ctx, op.ID)
		if err != nil || progress.Attempts != i || !progress.GroupDone || progress.MediaDone || progress.LastFailureAt == 0 {
			t.Fatal(progress, err)
		}
		if i < 5 {
			if progress.Status != "pending" || progress.NextRetryAt-progress.LastFailureAt != int64(1<<i) {
				t.Fatal("retry delay", progress)
			}
			if _, err = db.db.ExecContext(ctx, "UPDATE admin_operations SET next_retry_at=0 WHERE id=?", op.ID); err != nil {
				t.Fatal(err)
			}
		} else if progress.Status != "needs_attention" || progress.NextRetryAt != 0 {
			t.Fatal("must stop automatic retries", progress)
		}
	}
	if _, _, err = db.NextAdminCleanup(ctx); !errors.Is(err, ErrNotFound) {
		t.Fatal("retry budget ignored", err)
	}
	if s, err := db.RuntimeStats(ctx); err != nil || s.NeedsAttention != 1 || s.UnfinishedOperations != 1 {
		t.Fatal(s, err)
	}
	if _, err = db.RetryAdminOperation(ctx, "expired", op.ID); !errors.Is(err, ErrAdminSession) {
		t.Fatal("retry did not recheck administrator", err)
	}
	queued, err := db.RetryAdminOperation(ctx, admin, op.ID)
	if err != nil || queued.Status != "pending" || !queued.GroupDone || queued.Attempts != 5 || queued.ExpiresAt != op.ExpiresAt {
		t.Fatal(queued, err)
	}
	if s, err := db.RuntimeStats(ctx); err != nil || s.NeedsAttention != 0 || s.UnfinishedOperations != 1 {
		t.Fatal(s, err)
	}
	if _, err = db.db.ExecContext(ctx, "UPDATE admin_operations SET expires_at=? WHERE id=?", time.Now().Unix()-1, op.ID); err != nil {
		t.Fatal(err)
	}
	if _, err = db.AdminOperation(ctx, op.ID); !errors.Is(err, ErrNotFound) {
		t.Fatal(err)
	}
	if _, err = db.RetryAdminOperation(ctx, admin, op.ID); !errors.Is(err, ErrNotFound) {
		t.Fatal(err)
	}
	if _, _, err = db.NextAdminCleanup(ctx); !errors.Is(err, ErrNotFound) {
		t.Fatal(err)
	}
	if _, err = db.pruneExpired(ctx); err != nil {
		t.Fatal(err)
	}
	var remaining int
	if err = db.db.QueryRowContext(ctx, "SELECT (SELECT count(*) FROM admin_operations)+(SELECT count(*) FROM admin_operation_entries)").Scan(&remaining); err != nil || remaining != 0 {
		t.Fatal(remaining, err)
	}
}
