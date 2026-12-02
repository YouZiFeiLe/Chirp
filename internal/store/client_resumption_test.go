package store

import (
	"errors"
	"strings"
	"sync"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

func TestClientResumptionIsDeviceBoundAndKeepsSessionDeadline(t *testing.T) {
	db := openTestStore(t)
	ctx := t.Context()
	account := approvedAccount(t, db)
	mac := latestTestClient(t, db, "macos")
	device := testidentity.New("resume-mac")
	setup, verifier := beginSetup(t, db, account)
	first, err := finishSetup(t, db, setup, verifier, device)
	if err != nil || !strings.HasPrefix(first.ResumeToken, identity.ResumptionTokenPrefix) {
		t.Fatal("missing versioned resumption grant", err)
	}
	activated, err := time.Parse(time.RFC3339, first.Member.LastLoginAt)
	if err != nil || first.ExpiresAt != activated.Add(20*time.Hour).Unix() {
		t.Fatal("the live credential must retain its original 20-hour lifetime", err)
	}
	if _, err := db.MemberByCredential(ctx, first.ResumeToken); !errors.Is(err, ErrNotFound) {
		t.Fatal("resume handle accepted as bearer", err)
	}
	if _, err := db.BeginClientResumption(ctx, first.ResumeToken, "https://another.test", mac); !errors.Is(err, ErrInvalidAuthorization) {
		t.Fatal("wrong origin accepted", err)
	}
	if _, err := db.BeginClientResumption(ctx, first.ResumeToken, setupTestOrigin, latestTestClient(t, db, "ios")); !errors.Is(err, ErrInvalidAuthorization) {
		t.Fatal("wrong platform accepted", err)
	}
	challenge, err := db.BeginClientResumption(ctx, first.ResumeToken, setupTestOrigin, mac)
	if err != nil {
		t.Fatal(err)
	}
	message := identity.ResumptionMessage(setupTestOrigin, mac.Platform, first.Member.ParticipantIdentity(), first.ResumeToken, challenge, device.Device)
	wrong := identity.Sign(testidentity.New("different-device").Key, message)
	if _, err := db.CompleteClientResumption(ctx, first.ResumeToken, setupTestOrigin, wrong, mac); !errors.Is(err, ErrResumptionProof) {
		t.Fatal("copied grant worked with a different key", err)
	}
	entry, err := db.JoinRoom(ctx, first.Member, DefaultRoomID, 7, 0)
	if err != nil {
		t.Fatal(err)
	}
	access, unsubscribe := db.Changes().WatchAccess(first.Member.ID, DefaultRoomID)
	defer unsubscribe()
	signature := identity.Sign(device.Key, message)
	results := make(chan ClientLogin, 2)
	var wg sync.WaitGroup
	for range 2 {
		wg.Go(func() {
			login, err := db.CompleteClientResumption(ctx, first.ResumeToken, setupTestOrigin, signature, mac)
			if err == nil {
				results <- login
			} else if !errors.Is(err, ErrResumptionProof) {
				t.Error(err)
			}
		})
	}
	wg.Wait()
	close(results)
	if len(results) != 1 {
		t.Fatal("the challenge must have exactly one successful redemption")
	}
	resumed := <-results
	if resumed.Credential == first.Credential || resumed.ExpiresAt != first.ExpiresAt || resumed.Member.LoginID != first.Member.LoginID ||
		resumed.Member.LastLoginAt != first.Member.LastLoginAt || resumed.ResumeToken != "" {
		t.Fatal("resumption changed the grant, login generation or deadline")
	}
	select {
	case <-access:
	default:
		t.Fatal("bearer rotation did not wake existing streams")
	}
	if _, err := db.StreamAdmission(ctx, first.Credential, first.Member, entry.RoomID, entry.EntryID); !errors.Is(err, ErrAdmissionChanged) {
		t.Fatal("old bearer retained its room stream", err)
	}
	if until, err := db.StreamAdmission(ctx, resumed.Credential, resumed.Member, entry.RoomID, entry.EntryID); err != nil || until.Unix() != entry.ExpiresAt {
		t.Fatal("bearer rotation lost or extended the current entry", err)
	}
	if _, err := db.MemberByCredential(ctx, first.Credential); !errors.Is(err, ErrNotFound) {
		t.Fatal("previous bearer survived rotation", err)
	}
	if m, err := db.MemberByCredential(ctx, resumed.Credential); err != nil || m.JoinSequence != 7 {
		t.Fatal("current bearer did not retain the room sequence", err)
	}
	next, err := db.BeginClientResumption(ctx, first.ResumeToken, setupTestOrigin, mac)
	if err != nil || next == challenge {
		t.Fatal("could not recover from a lost response with a fresh challenge", err)
	}
	if _, err := db.CompleteClientResumption(ctx, first.ResumeToken, setupTestOrigin, signature, mac); !errors.Is(err, ErrResumptionProof) {
		t.Fatal("previous signature accepted on a new challenge", err)
	}
}

func TestClientResumptionWorksInFinalHourAndSharesBearerCutoff(t *testing.T) {
	db := openTestStore(t)
	ctx := t.Context()
	mac := latestTestClient(t, db, "macos")
	device := testidentity.New("deadline")
	setup, verifier := beginSetup(t, db, approvedAccount(t, db))
	login, err := finishSetup(t, db, setup, verifier, device)
	if err != nil {
		t.Fatal(err)
	}
	// Move the original login to its final 30 seconds, past hour 19.
	deadline := time.Now().Add(30 * time.Second)
	activation := deadline.Add(-ClientCredentialTTL).UTC().Format(time.RFC3339)
	if _, err = db.db.Exec("UPDATE members SET last_login_at=?, credential_expires_at=? WHERE id=?", activation, deadline.Unix(), login.Member.ID); err != nil {
		t.Fatal(err)
	}
	challenge, err := db.BeginClientResumption(ctx, login.ResumeToken, setupTestOrigin, mac)
	if err != nil {
		t.Fatal(err)
	}
	var challengeDeadline int64
	if err = db.db.QueryRow("SELECT challenge_expires_at FROM client_login_resumptions WHERE member_id=?", login.Member.ID).Scan(&challengeDeadline); err != nil || challengeDeadline != deadline.Unix() {
		t.Fatal("the challenge extends past the business credential", err)
	}
	signature := identity.Sign(device.Key, identity.ResumptionMessage(setupTestOrigin, mac.Platform,
		login.Member.ParticipantIdentity(), login.ResumeToken, challenge, device.Device))
	resumed, err := db.CompleteClientResumption(ctx, login.ResumeToken, setupTestOrigin, signature, mac)
	if err != nil || resumed.ExpiresAt != deadline.Unix() || resumed.Member.LastLoginAt != activation {
		t.Fatal("final-hour resumption changed the original deadline", err)
	}
	challenge, err = db.BeginClientResumption(ctx, login.ResumeToken, setupTestOrigin, mac)
	if err != nil {
		t.Fatal(err)
	}
	signature = identity.Sign(device.Key, identity.ResumptionMessage(setupTestOrigin, mac.Platform,
		login.Member.ParticipantIdentity(), login.ResumeToken, challenge, device.Device))
	if _, err = db.db.Exec("UPDATE members SET credential_expires_at=unixepoch() WHERE id=?", login.Member.ID); err != nil {
		t.Fatal(err)
	}
	if _, err = db.BeginClientResumption(ctx, login.ResumeToken, setupTestOrigin, mac); !errors.Is(err, ErrInvalidAuthorization) {
		t.Fatal("expired grant obtained a challenge", err)
	}
	if _, err = db.CompleteClientResumption(ctx, login.ResumeToken, setupTestOrigin, signature, mac); !errors.Is(err, ErrInvalidAuthorization) {
		t.Fatal("a challenge issued before the cutoff restored an expired grant", err)
	}
	if _, err = db.MemberByCredential(ctx, resumed.Credential); !errors.Is(err, ErrNotFound) {
		t.Fatal("the bearer survived its own cutoff", err)
	}
}

func TestRestartPreservesOnlineLoginAndPendingSetup(t *testing.T) {
	db := openTestStore(t)
	account := approvedAccount(t, db)
	device := testidentity.New("restart")
	setup, verifier := beginSetup(t, db, account)
	online, err := finishSetup(t, db, setup, verifier, device)
	if err != nil {
		t.Fatal(err)
	}
	pending, verifier := beginSetup(t, db, account)
	path := db.Path()
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}
	reopened, err := Open(t.Context(), path)
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.Close()
	if _, err = reopened.MemberByCredential(t.Context(), online.Credential); err != nil {
		t.Fatal("restart lost the existing login", err)
	}
	if _, err = reopened.BeginClientResumption(t.Context(), online.ResumeToken, setupTestOrigin, latestTestClient(t, reopened, "macos")); err != nil {
		t.Fatal("restart lost the active resumption", err)
	}
	next, err := finishSetup(t, reopened, pending, verifier, device)
	if err != nil || next.ResumeToken == "" || next.ExpiresAt > time.Now().Add(ClientCredentialTTL).Unix() {
		t.Fatal("restart lost or extended the pending authorization", err)
	}
}

func TestClientResumptionRespectsAnEarlierCertificateExpiry(t *testing.T) {
	db := openTestStore(t)
	setup, verifier := beginSetup(t, db, approvedAccount(t, db))
	device := testidentity.New("short-certificate")
	leaf := &device.Device.Certificates[0]
	leaf.NotAfter = time.Now().Add(time.Hour).Unix()
	leaf.Signature = identity.Sign(device.Root, leaf.Message())
	login, err := finishSetup(t, db, setup, verifier, device)
	if err != nil || login.ResumeToken == "" || login.ExpiresAt != leaf.NotAfter {
		t.Fatal("the device certificate should cap both the live login and its grant", err)
	}
}

func TestResumptionRequiresVersionedHandle(t *testing.T) {
	db := openTestStore(t)
	ctx := t.Context()
	mac := latestTestClient(t, db, "macos")
	login := activateIdentity(t, db, approvedAccount(t, db), testidentity.New("token-version"))
	token := "resume_" + strings.TrimPrefix(login.ResumeToken, identity.ResumptionTokenPrefix)
	if _, err := db.db.ExecContext(ctx, "UPDATE client_login_resumptions SET token_hash=? WHERE member_id=?", tokenHash(token), login.Member.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := db.BeginClientResumption(ctx, token, setupTestOrigin, mac); !errors.Is(err, ErrInvalidAuthorization) {
		t.Fatal("unversioned token obtained a challenge", err)
	}
}

func TestActivationWithoutResumptionClearsPreviousLoginGrants(t *testing.T) {
	db := openTestStore(t)
	ctx := t.Context()
	account := approvedAccount(t, db)
	device := testidentity.New(t.Name())
	previous := activateIdentity(t, db, account, device)
	if _, err := db.JoinRoom(ctx, previous.Member, DefaultRoomID, 1, 0); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ReserveRoom(ctx, previous.Member, DefaultRoomID, 2, 0); err != nil {
		t.Fatal(err)
	}
	mac := latestTestClient(t, db, "macos")
	setup, verifier := beginSetup(t, db, account)
	challenge, err := db.BindIdentityChallenge(ctx, setup.Token, verifier, setupTestOrigin, mac, device.Device)
	if err != nil {
		t.Fatal(err)
	}
	signature := identity.Sign(device.Key, identity.ActivationMessage(setupTestOrigin, setup.AccountID, mac.ClientID(),
		setup.Token, verifier, challenge, device.Device))
	login, err := db.CompleteIdentitySetup(ctx, setup.Token, verifier, setupTestOrigin, signature, mac, device.Device, IdentitySetupOptions{DeviceName: "Mac"})
	if err != nil || login.ResumeToken != "" {
		t.Fatal("unexpected resumption grant", err)
	}
	if _, err := db.BeginClientResumption(ctx, previous.ResumeToken, setupTestOrigin, mac); !errors.Is(err, ErrInvalidAuthorization) {
		t.Fatal("previous login retained its resumption grant", err)
	}
	for _, table := range []string{"client_login_resumptions", "room_join_reservations", "room_admissions", "identity_setups"} {
		var count int
		if err := db.db.QueryRowContext(ctx, "SELECT count(*) FROM "+table+" WHERE member_id=?", login.Member.ID).Scan(&count); err != nil || count != 0 {
			t.Fatalf("%s retained %d obsolete rows: %v", table, count, err)
		}
	}
}

func TestClientResumptionRechecksAuthorityAfterChallenge(t *testing.T) {
	for _, change := range []string{"logout", "new login", "deadline", "challenge expiry", "disabled", "revoked device"} {
		t.Run(change, func(t *testing.T) {
			db := openTestStore(t)
			ctx := t.Context()
			mac := latestTestClient(t, db, "macos")
			device := testidentity.New("resume-revoked")
			account := approvedAccount(t, db)
			setup, verifier := beginSetup(t, db, account)
			login, err := finishSetup(t, db, setup, verifier, device)
			if err != nil {
				t.Fatal(err)
			}
			challenge, err := db.BeginClientResumption(ctx, login.ResumeToken, setupTestOrigin, mac)
			if err != nil {
				t.Fatal(err)
			}
			sig := identity.Sign(device.Key, identity.ResumptionMessage(setupTestOrigin, mac.Platform,
				login.Member.ParticipantIdentity(), login.ResumeToken, challenge, device.Device))
			switch change {
			case "logout":
				err = db.RevokeClientCredential(ctx, login.Credential)
			case "new login":
				next, v := beginSetup(t, db, account)
				_, err = finishSetup(t, db, next, v, device)
			case "deadline":
				_, err = db.db.Exec("UPDATE members SET credential_expires_at=? WHERE id=?", time.Now().Unix(), login.Member.ID)
			case "challenge expiry":
				_, err = db.db.Exec("UPDATE client_login_resumptions SET challenge_expires_at=? WHERE member_id=?", time.Now().Unix(), login.Member.ID)
			case "disabled":
				err = db.DisableMember(ctx, login.Member.ID)
			case "revoked device":
				_, err = db.db.Exec("INSERT INTO identity_blacklist(kind,subject,account_id,account_key,username,created_at) VALUES('device',?,?,?,?,?)",
					device.Device.LeafKey(), login.Member.ID, device.Device.AccountKey, "test", time.Now().Unix())
			}
			if err != nil {
				t.Fatal(err)
			}
			want := ErrInvalidAuthorization
			switch change {
			case "challenge expiry":
				want = ErrResumptionProof
			case "revoked device":
				want = ErrBlacklisted
			}
			if _, err = db.CompleteClientResumption(ctx, login.ResumeToken, setupTestOrigin, sig, mac); !errors.Is(err, want) {
				t.Fatal("resumption ignored loss of authority", err)
			}
		})
	}
}
