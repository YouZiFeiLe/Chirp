package store

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testdb"
)

func TestConcurrentApprovalsAcrossPools(t *testing.T) {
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
	var requests []RegistrationRequest
	for i := range 48 {
		name := fmt.Sprintf("Friend%c%c", 'A'+i/26, 'A'+i%26)
		id := NewPasskeyID()
		request, err := one.RegisterPasskey(ctx, PasskeyAccount{ID: id, Nickname: name, CredentialID: []byte{byte(i + 1)}, CredentialJSON: []byte(`{}`)})
		if err != nil {
			t.Fatal(err)
		}
		requests = append(requests, request)
	}
	var group sync.WaitGroup
	for i, request := range requests {
		db := []*Store{one, two}[i%2]
		group.Go(func() {
			if _, err := db.ApproveRegistration(ctx, request.RequestID); err != nil {
				t.Error(err)
			}
		})
	}
	group.Wait()
	members, err := one.ListMembers(ctx)
	if err != nil || len(members) != 48 {
		t.Fatal("approved member missing", err)
	}
}

func TestCeremonySingleUseAndExpiry(t *testing.T) {
	s := openTestStore(t)
	ctx := context.Background()
	const token = "test-token"
	if err := s.SavePasskeyCeremony(ctx, token, "", "register", []byte(`{"session":1}`), time.Now().Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	if _, err := s.ConsumePasskeyCeremony(ctx, token, "login"); !errors.Is(err, ErrNotFound) {
		t.Fatal("wrong ceremony type accepted", err)
	}
	if _, err := s.ConsumePasskeyCeremony(ctx, token, "register"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.ConsumePasskeyCeremony(ctx, token, "register"); !errors.Is(err, ErrNotFound) {
		t.Fatal("replayed ceremony accepted", err)
	}
	if err := s.SavePasskeyCeremony(ctx, token, "", "login", []byte(`{}`), time.Now().Add(-time.Minute)); err != nil {
		t.Fatal(err)
	}
	if _, err := s.ConsumePasskeyCeremony(ctx, token, "login"); !errors.Is(err, ErrNotFound) {
		t.Fatal("expired ceremony accepted", err)
	}
}
