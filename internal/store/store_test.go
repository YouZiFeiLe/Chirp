package store

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testdb"
)

func openTestStore(t *testing.T) *Store {
	t.Helper()
	dsn := testdb.Path(t)
	s, err := Open(context.Background(), dsn)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	testdb.SeedRooms(t, dsn)
	return s
}

// addTestMember supplies an active login for tests of room and storage operations.
// Enrollment and credential lifetime tests exercise the real setup flow instead.
func addTestMember(t *testing.T, db *Store, name string) (Member, string) {
	t.Helper()
	now := time.Now().UTC()
	m := Member{
		ID: randomID("member_", 12), DisplayName: name, Enabled: true,
		CreatedAt: now.Format(time.RFC3339), UpdatedAt: now.Format(time.RFC3339),
		LoginID: randomID("login_", 12), CredentialExpiresAt: now.Add(ClientCredentialTTL).Unix(),
	}
	token := randomID("chirp_", 32)
	_, err := db.write(t.Context(), `INSERT INTO members(id,display_name,created_at,updated_at,login_id,credential_hash,credential_expires_at)
		VALUES(?,?,?,?,?,?,?)`, m.ID, m.DisplayName, m.CreatedAt, m.UpdatedAt, m.LoginID, tokenHash(token), m.CredentialExpiresAt)
	if err != nil {
		t.Fatal(err)
	}
	nickname := strings.Map(func(r rune) rune { return 'a' + r%26 }, randomID("", 9))
	_, err = db.write(t.Context(), `INSERT INTO passkey_accounts(id,nickname,request_id,member_id,created_at,approved_at)
		VALUES(?,?,?,?,?,?)`, m.ID, nickname, m.ID, m.ID, m.CreatedAt, m.CreatedAt)
	if err != nil {
		t.Fatal(err)
	}
	return m, token
}

func TestRoomInitializationAndEngine(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	r, err := s.Room(ctx, DefaultRoomID)
	if err != nil || r.RoomID != DefaultRoomID {
		t.Fatal("default room is unavailable", err)
	}
	e, err := s.Engine(ctx)
	if err != nil || e.Version != SQLiteVersion {
		t.Fatal("wrong actual SQLite engine", err)
	}
}

func TestMemberEditingAndDeletion(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	member, credential := addTestMember(t, s, "original")
	updated, err := s.UpdateMember(ctx, member.ID, "  renamed  ", false)
	if err != nil || updated.Enabled || updated.DisplayName != "renamed" || updated.CreatedAt != member.CreatedAt {
		t.Fatal("member update failed", err)
	}
	if stored, err := s.MemberByCredential(ctx, credential); err != nil || stored != updated {
		t.Fatal("editing replaced the member credential", err)
	}
	if _, err := s.UpdateMember(ctx, member.ID, "bad\nname", true); !errors.Is(err, ErrInvalidName) {
		t.Fatal("control characters accepted", err)
	}
	if _, err := s.UpdateMember(ctx, "missing", "test", true); !errors.Is(err, ErrNotFound) {
		t.Fatal("unknown member was updated", err)
	}
	if err := s.DeleteMember(ctx, member.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := s.MemberByCredential(ctx, credential); !errors.Is(err, ErrNotFound) {
		t.Fatal("deleted member remains authorized")
	}
	if err := s.DeleteMember(ctx, member.ID); !errors.Is(err, ErrNotFound) {
		t.Fatal("missing member deletion succeeded")
	}
}
