package identity_test

import (
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

func TestCertificateDelegation(t *testing.T) {
	owner := testidentity.New("owner")
	child := testidentity.Child(owner, "new-device", false)
	if err := child.Device.Validate(time.Now()); err != nil {
		t.Fatal(err)
	}
	grandchild := testidentity.Child(child, "unauthorized-delegation", false)
	if grandchild.Device.Validate(time.Now()) == nil {
		t.Fatal("device without enrollment permission issued a certificate")
	}
}

func TestRoomContextRejectsPolicyOverrides(t *testing.T) {
	for name, change := range map[string]func(*identity.RoomPolicy){
		"owner":       func(p *identity.RoomPolicy) { p.OwnerKey = "owner" },
		"members":     func(p *identity.RoomPolicy) { p.Members = []string{"member"} },
		"revocations": func(p *identity.RoomPolicy) { p.RevokedDevices = []string{"device"} },
		"room":        func(p *identity.RoomPolicy) { p.RoomID = "other" },
		"version":     func(p *identity.RoomPolicy) { p.Version++ },
		"signature":   func(p *identity.RoomPolicy) { p.Signature = "extra" },
	} {
		t.Run(name, func(t *testing.T) {
			policy := identity.MutualRoom("https://example.test:443", "friends")
			change(&policy)
			if policy.Validate() == nil {
				t.Fatal("accepted a modified room context")
			}
		})
	}
}

func TestEntryBindingCannotBeMovedAcrossIdentitiesRoomsOrMLSKeys(t *testing.T) {
	owner := testidentity.New("entry-owner")
	policy := identity.MutualRoom("https://example.test:443", "friends")
	binding := owner.Binding(policy, "member.login.entry", owner.Device.LeafKey())
	if binding.Validate(policy, time.Now()) != nil {
		t.Fatal("valid binding failed")
	}
	for _, mutate := range []func(*identity.EntryBinding){func(e *identity.EntryBinding) { e.Identity = "other.login.entry" }, func(e *identity.EntryBinding) { e.RoomID = "other" }, func(e *identity.EntryBinding) { e.MLSKey = testidentity.New("replacement").Device.LeafKey() }, func(e *identity.EntryBinding) { e.Nonce = identity.Hash([]byte("replayed")) }} {
		copy := binding
		mutate(&copy)
		if copy.Validate(policy, time.Now()) == nil {
			t.Fatal("modified binding accepted")
		}
	}
}
