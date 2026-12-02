package store

import (
	"errors"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

func TestIdentitySignalsAreSignedAndBoundToBothCurrentRoomEntries(t *testing.T) {
	db := openTestStore(t)
	accountA := approvedAccount(t, db)
	accountB := PasskeyAccount{ID: "account_signals_b", Nickname: "Bobby", CredentialID: []byte("signals-public-b"), CredentialJSON: []byte(`{}`)}
	request, err := db.RegisterPasskey(t.Context(), accountB)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = db.ApproveRegistration(t.Context(), request.RequestID); err != nil {
		t.Fatal(err)
	}
	a, b := testidentity.New("signals-a"), testidentity.New("signals-b")
	loginA, loginB := activateIdentity(t, db, accountA, a), activateIdentity(t, db, accountB, b)
	entryA, err := db.JoinRoom(t.Context(), loginA.Member, "friends", 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	entryB, err := db.JoinRoom(t.Context(), loginB.Member, "friends", 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	signal := identity.Signal{ID: identity.Hash([]byte("test signal")), Origin: setupTestOrigin, RoomID: "friends", Sender: loginA.Member.ID, Recipient: loginB.Member.ID, SenderEntry: entryA.Identity(), RecipientEntry: entryB.Identity(), Kind: "sas", Payload: `{"kind":"Request"}`, ExpiresAt: time.Now().Add(time.Minute).Unix(), Device: a.Device}
	if err = db.SendIdentitySignal(t.Context(), loginA.Member, signal); !errors.Is(err, ErrDeviceIdentity) {
		t.Fatal("unsigned verification accepted", err)
	}
	signal.Signature = identity.Sign(a.Key, signal.Message())
	if err = db.SendIdentitySignal(t.Context(), loginA.Member, signal); err != nil {
		t.Fatal(err)
	}
	received, err := db.IdentitySignals(t.Context(), loginB.Member, 0)
	if err != nil || len(received) != 1 || received[0].Signal.Signature != signal.Signature {
		t.Fatal("signal routing failed", received, err)
	}
	received, err = db.IdentitySignals(t.Context(), loginA.Member, 0)
	if err != nil || len(received) != 0 {
		t.Fatal("recipient isolation failed", received, err)
	}
	if err = db.LeaveRoom(t.Context(), loginB.Member, "friends", entryB.EntryID); err != nil {
		t.Fatal(err)
	}
	if err = db.SendIdentitySignal(t.Context(), loginA.Member, signal); !errors.Is(err, ErrDeviceIdentity) {
		t.Fatal("old room entry still accepted signals", err)
	}
}
