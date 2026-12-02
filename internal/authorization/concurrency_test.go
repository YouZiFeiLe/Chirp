package authorization

import (
	"bytes"
	"crypto/ed25519"
	"encoding/json"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

func appendStatus(t testing.TB, s *Server, event Event) int {
	t.Helper()
	body, err := json.Marshal(event)
	if err != nil {
		t.Fatal(err)
	}
	w := httptest.NewRecorder()
	s.Handler().ServeHTTP(w, httptest.NewRequest("POST", "/v5/append", bytes.NewReader(body)))
	return w.Code
}

func TestSeparateWritersCannotOverwriteACommittedHead(t *testing.T) {
	t.Parallel()
	key := ed25519.NewKeyFromSeed(make([]byte, 32))
	path := filepath.Join(t.TempDir(), "authority.db")
	first, err := Open(path, testOrigin, key)
	if err != nil {
		t.Fatal(err)
	}
	defer first.Close()
	second, err := Open(path, testOrigin, key)
	if err != nil {
		t.Fatal(err)
	}
	defer second.Close()
	owner := testidentity.New("CAS")
	initial := signedEvent(emptyState(owner.Device.AccountKey), owner, "enroll", "", nil)
	if appendStatus(t, first, initial) != 204 {
		t.Fatal("enrollment")
	}
	account, err := first.account(t.Context(), owner.Device.AccountKey)
	if err != nil {
		t.Fatal(err)
	}
	state, err := replay(account)
	if err != nil {
		t.Fatal(err)
	}
	revoke := signedEvent(state, owner, "revoke", owner.Device.LeafKey(), nil)
	social := identity.SocialEvent{Origin: testOrigin, AccountID: "owner", Version: 1, Operation: "friend", FriendID: "friend", FriendKey: owner.Device.AccountKey, Signer: owner.Device}
	social.Signature = identity.Sign(owner.Key, social.Message())
	trust := signedEvent(state, owner, "social", "", &social)
	start := make(chan struct{})
	result := make(chan int, 2)
	go func() { <-start; result <- appendStatus(t, first, revoke) }()
	go func() { <-start; result <- appendStatus(t, second, trust) }()
	close(start)
	a, b := <-result, <-result
	if !((a == 204 && b == 409) || (a == 409 && b == 204)) {
		t.Fatalf("writers returned %d, %d", a, b)
	}
	stored, err := first.account(t.Context(), owner.Device.AccountKey)
	if err != nil || len(stored.Records) != 2 {
		t.Fatalf("history lost: %v", err)
	}
	winner := stored.Records[1].Event
	if appendStatus(t, first, winner) != 204 {
		t.Fatal("idempotent retry")
	}
}

func TestBackwardClockCannotCorruptHistory(t *testing.T) {
	t.Parallel()
	s, err := Open(filepath.Join(t.TempDir(), "authority.db"), testOrigin, ed25519.NewKeyFromSeed(make([]byte, 32)))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	now := time.Now()
	s.now = func() time.Time { return now }
	owner := testidentity.New("clock")
	if appendStatus(t, s, signedEvent(emptyState(owner.Device.AccountKey), owner, "enroll", "", nil)) != 204 {
		t.Fatal("enrollment")
	}
	account, _ := s.account(t.Context(), owner.Device.AccountKey)
	state, _ := replay(account)
	event := signedEvent(state, owner, "revoke", owner.Device.LeafKey(), nil)
	now = now.Add(-time.Second)
	if appendStatus(t, s, event) != 503 {
		t.Fatal("backward time accepted")
	}
	stored, _ := s.account(t.Context(), owner.Device.AccountKey)
	if len(stored.Records) != 1 {
		t.Fatal("failed write changed history")
	}
	now = now.Add(time.Second)
	if appendStatus(t, s, event) != 204 {
		t.Fatal("normal time rejected")
	}
}

func TestOrdinaryCapacityKeepsRoomForRevocation(t *testing.T) {
	t.Parallel()
	owner := testidentity.New("capacity")
	state := emptyState(owner.Device.AccountKey)
	now := time.Now()
	e := signedEvent(state, owner, "enroll", "", nil)
	if err := state.Apply(e, now); err != nil {
		t.Fatal(err)
	}
	state.Version = MaxOrdinaryRecords
	if state.Apply(signedEvent(state, owner, "enroll", "", nil), now) == nil {
		t.Fatal("ordinary quota bypass")
	}
	if err := state.Apply(signedEvent(state, owner, "revoke", owner.Device.LeafKey(), nil), now); err != nil {
		t.Fatal(err)
	}
	if state.Active(owner.Device, now) {
		t.Fatal("revocation was not applied")
	}
	if s, err := Open(filepath.Join(t.TempDir(), "db"), "https://"+strings.Repeat("a", 2050)+".test:443", ed25519.NewKeyFromSeed(make([]byte, 32))); err == nil {
		s.Close()
		t.Fatal("unbounded origin")
	}
}

func TestFullOrdinaryHistoryStillAcceptsRevocationAndCompleteSnapshot(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "authority.db")
	owner := testidentity.New("byte-capacity")
	now := time.Now()
	state := emptyState(owner.Device.AccountKey)
	enrolled := signedEvent(state, owner, "enroll", "", nil)
	if err := state.Apply(enrolled, now); err != nil {
		t.Fatal(err)
	}
	s := openAuthority(t, path)
	s.now = func() time.Time { return now }
	if appendStatus(t, s, enrolled) != 204 {
		t.Fatal("enrollment")
	}
	var rejected Event
	for i := int64(1); ; i++ {
		previous := ""
		if len(state.Social) > 0 {
			previous = state.Social[len(state.Social)-1].Hash()
		}
		social := identity.SocialEvent{Origin: testOrigin, AccountID: "owner", Version: i, PreviousHash: previous, Operation: "friend", FriendID: "friend", FriendKey: owner.Device.AccountKey, Name: strings.Repeat("n", 320), Signer: owner.Device}
		social.Signature = identity.Sign(owner.Key, social.Message())
		event := signedEvent(state, owner, "social", "", &social)
		status := appendStatus(t, s, event)
		if status == 503 {
			rejected = event
			break
		}
		if status != 204 {
			t.Fatalf("unexpected status for social event %d: HTTP %d", i, status)
		}
		if err := state.Apply(event, now); err != nil {
			t.Fatal(err)
		}
	}
	before, err := s.account(t.Context(), state.Root)
	if err != nil || int64(len(before.Records)) != state.Version {
		t.Fatal("rejected append changed history", err)
	}
	stored, _ := json.Marshal(before)
	extra, _ := json.Marshal(Record{Event: rejected, AcceptedAt: now.Unix()})
	if len(stored) > 512<<10 || len(stored)+1+len(extra) <= 512<<10 {
		t.Fatal("unexpected ordinary history byte limit")
	}
	if appendStatus(t, s, signedEvent(state, owner, "revoke", owner.Device.LeafKey(), nil)) != 204 {
		t.Fatal("revocation reserve unavailable")
	}
	request := SnapshotRequest{Origin: testOrigin, Nonce: identity.Hash([]byte("challenge")), Roots: []string{state.Root, testidentity.New("empty-root").Device.AccountKey}}
	snapshotResponse(t, s, request, nil, 200)
}

func TestSeparateWritersShareLastAccountSlot(t *testing.T) {
	t.Parallel()
	path := filepath.Join(t.TempDir(), "authority.db")
	first, second := openAuthority(t, path), openAuthority(t, path)
	tx, err := first.db.BeginTx(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	for i := range maxAccounts - 1 {
		root := identity.Hash([]byte(strconv.Itoa(i)))
		if _, err = tx.Exec("INSERT INTO authorization_accounts VALUES(?,0,'','')", root); err != nil {
			t.Fatal(err)
		}
	}
	if err = tx.Commit(); err != nil {
		t.Fatal(err)
	}
	start, done := make(chan struct{}), make(chan int, 2)
	for i, s := range []*Server{first, second} {
		owner := testidentity.New("last slot " + strconv.Itoa(i))
		e := signedEvent(emptyState(owner.Device.AccountKey), owner, "enroll", "", nil)
		go func() { <-start; done <- appendStatus(t, s, e) }()
	}
	close(start)
	a, b := <-done, <-done
	if !((a == 204 && b == 503) || (b == 204 && a == 503)) {
		t.Fatalf("last slot returned %d,%d", a, b)
	}
	var count int
	if err = first.db.QueryRow("SELECT count(*) FROM authorization_accounts").Scan(&count); err != nil || count != maxAccounts {
		t.Fatal(count, err)
	}
}
