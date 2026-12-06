package testclient

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"strings"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

// Activate claims a fixture's one-time authorization and signs the store's challenge.
func Activate(
	ctx context.Context, db *store.Store, client store.ClientIdentity, device testidentity.Client,
	origin, code, verifier string, deviceFlow bool,
) (store.ClientLogin, error) {
	setup, err := db.BeginIdentitySetup(ctx, code, verifier, client.ClientID(), origin, client, deviceFlow)
	if err != nil {
		return store.ClientLogin{}, err
	}
	challenge, err := db.BindIdentityChallenge(ctx, setup.Token, verifier, setup.Origin, client, device.Device)
	if err != nil {
		return store.ClientLogin{}, err
	}
	message := identity.ActivationMessage(setup.Origin, setup.AccountID, client.ClientID(), setup.Token, verifier, challenge, device.Device)
	return db.CompleteIdentitySetup(ctx, setup.Token, verifier, setup.Origin, identity.Sign(device.Key, message),
		client, device.Device, store.IdentitySetupOptions{DeviceName: "Fixture"})
}

// Login signs in a registered test account using a browser code and a device key.
func Login(ctx context.Context, db *store.Store, account store.PasskeyAccount, device testidentity.Client) (store.ClientLogin, error) {
	client, err := Latest(ctx, db, "macos")
	if err != nil {
		return store.ClientLogin{}, err
	}
	verifier := strings.Repeat("v", 43)
	hash := sha256.Sum256([]byte(verifier))
	code, err := db.CreateClientAuthorization(ctx, account, account.CredentialJSON, store.ClientAuthorization{
		ClientID: client.ClientID(), RedirectURI: store.AppleClientRedirectURI, State: strings.Repeat("s", 43),
		CodeChallenge: base64.RawURLEncoding.EncodeToString(hash[:]), CodeChallengeMethod: "S256",
	})
	if err != nil {
		return store.ClientLogin{}, err
	}
	return Activate(ctx, db, client, device, "https://fixture.test", code, verifier, false)
}

// AddMember registers, approves and activates an isolated test member.
func AddMember(ctx context.Context, db *store.Store, name string) (store.Member, string, error) {
	member, token, _, err := AddMemberWithDevice(ctx, db, name)
	return member, token, err
}

// AddMemberWithDevice also returns the signing identity for group protocol tests.
func AddMemberWithDevice(ctx context.Context, db *store.Store, name string) (store.Member, string, testidentity.Client, error) {
	id := store.NewPasskeyID()
	// Registration names must contain only ASCII letters. Display names need not.
	digest := sha256.Sum256([]byte(id))
	var nickname [15]byte
	for i := range nickname {
		nickname[i] = 'a' + digest[i]%26
	}
	account := store.PasskeyAccount{ID: id, Nickname: string(nickname[:]), CredentialID: []byte(id), CredentialJSON: []byte("{}")}
	request, err := db.RegisterPasskey(ctx, account)
	if err != nil {
		return store.Member{}, "", testidentity.Client{}, err
	}
	member, err := db.ApproveRegistration(ctx, request.RequestID)
	if err != nil {
		return store.Member{}, "", testidentity.Client{}, err
	}
	if _, err = db.UpdateMember(ctx, member.ID, name, true); err != nil {
		return store.Member{}, "", testidentity.Client{}, err
	}
	device := testidentity.New(id)
	login, err := Login(ctx, db, account, device)
	return login.Member, login.Credential, device, err
}
