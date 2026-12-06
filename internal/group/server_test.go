package group

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	v5 "gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

const testOrigin = "https://fixture.test:443"

var httpDevice = testidentity.New("group-http-device")

type testDevices struct{}

func (testDevices) LoginDevice(context.Context, string, string) (v5.Device, error) {
	return httpDevice.Device, nil
}

func (testDevices) ReservationAllowed(context.Context, string, store.Member, string) (bool, error) {
	return false, nil
}

func (testDevices) CommitReservation(context.Context, string, store.Member, string, []string) error {
	return store.ErrAdmissionChanged
}

func bindHTTPPeer(h *roomHub, peer hubPeer) {
	binding := httpDevice.Binding(*h.identityPolicy, peer.identity(), base64.StdEncoding.EncodeToString(peer.key))
	h.mu.Lock()
	h.members[peer.identity()].Binding = &binding
	h.mu.Unlock()
}

type identityStore struct {
	testDevices
	changes        store.Changes
	member         store.Member
	reserved       bool
	unavailable    bool
	authorityError bool
	touches        int
}

func (s *identityStore) Changes() *store.Changes { return &s.changes }

func (s *identityStore) ReservationAllowed(_ context.Context, room string, m store.Member, entry string) (bool, error) {
	return s.reserved && room == store.DefaultRoomID && entry == testEntryID && m == s.member, nil
}

func (s *identityStore) StreamAdmission(ctx context.Context, token string, m store.Member, roomID, entryID string) (time.Time, error) {
	current, err := s.MemberByCredential(ctx, token)
	if err != nil || current.ParticipantIdentity() != m.ParticipantIdentity() {
		return time.Time{}, store.ErrAdmissionChanged
	}
	ok, err := s.AdmissionAllowed(ctx, roomID, store.AdmissionIdentity(m, entryID))
	if !ok && err == nil {
		err = store.ErrAdmissionChanged
	}
	return time.Now().Add(store.AdmissionTTL), err
}

func (s *identityStore) MemberByCredential(_ context.Context, token string) (store.Member, error) {
	if token != "current-credential" {
		return store.Member{}, store.ErrNotFound
	}
	return s.member, nil
}
func (s *identityStore) AdmissionAllowed(context.Context, string, string) (bool, error) {
	if s.authorityError {
		return false, errors.New("authority offline")
	}
	return !s.unavailable, nil
}
func (s *identityStore) ActiveAdmissions(context.Context) (map[string]string, error) {
	if s.authorityError {
		return nil, errors.New("authority offline")
	}
	result := map[string]string{}
	if !s.unavailable {
		result[store.AdmissionIdentity(s.member, testEntryID)] = "friends"
	}
	return result, nil
}
func (s *identityStore) TouchAdmission(context.Context, string, string) error {
	s.touches++
	return nil
}
func (s *identityStore) Room(_ context.Context, id string) (store.RoomConfig, error) {
	if !store.ValidRoomID(id) || id == "unknown" {
		return store.RoomConfig{}, store.ErrNotFound
	}
	return store.RoomConfig{RoomID: id}, nil
}

func TestUnusedRoomConfigsAreReclaimedAfterTheIdleWindow(t *testing.T) {
	s := New(&identityStore{}, DefaultPolicy(), slog.Default(), testOrigin)
	for i := range 256 {
		req := httptest.NewRequest("GET", "/", nil)
		req.SetPathValue("room", "room-"+strconv.Itoa(i))
		hub, release := s.publicHub(httptest.NewRecorder(), req)
		if hub == nil {
			t.Fatal("room config not acquired", i)
		}
		release()
	}
	now := time.Now()
	s.pruneIdleHubs(now.Add(time.Minute))
	if len(s.hubs) != 257 {
		t.Fatal("recent configs lost their server IDs", len(s.hubs))
	}
	s.pruneIdleHubs(now.Add(nonceLifetime))
	if len(s.hubs) != 1 || s.hubs[store.DefaultRoomID] == nil {
		t.Fatal("idle room configs retained", len(s.hubs))
	}
}

func TestIdleHubCollectionPreservesRequestsMembersAndReplayWindow(t *testing.T) {
	s := New(&identityStore{}, DefaultPolicy(), slog.Default(), testOrigin)
	req := httptest.NewRequest("GET", "/", nil)
	req.SetPathValue("room", "room-2")
	hub, release := s.publicHub(httptest.NewRecorder(), req)
	p := peer("peer")
	old := Request{RoomID: hub.roomID, EntryID: testEntryID, ServerID: hub.serverID, Operation: "join"}
	now := time.Now()
	hub.now = func() time.Time { return now }
	future := now.Add(3 * nonceLifetime)
	s.pruneIdleHubs(future)
	if s.hubs[hub.roomID] != hub {
		t.Fatal("collected the hub during a request")
	}
	state, err := hub.apply(p.member, p.key, "join-nonce", old)
	if err != nil {
		t.Fatal(err)
	}
	release()
	s.pruneIdleHubs(future)
	if s.hubs[hub.roomID] != hub {
		t.Fatal("collected a hub with a member")
	}
	apply(t, hub, p, Request{Operation: "leave", SessionID: state.SessionID})
	s.pruneIdleHubs(now.Add(time.Minute))
	if _, err := hub.apply(p.member, p.key, "join-nonce", old); !errors.Is(err, ErrReplay) {
		t.Fatal("idle sweep forgot an unexpired proof", err)
	}
	_, closeStream := hub.registerStream(p.identity())
	s.pruneIdleHubs(future)
	if s.hubs[hub.roomID] != hub {
		t.Fatal("collected a hub while a stream was closing")
	}
	closeStream()
	defaultHub := s.hubs[store.DefaultRoomID]
	defaultHub.mu.Lock()
	err = defaultHub.consumeNonceLocked("peer", "default-nonce", now)
	defaultHub.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	s.pruneIdleHubs(future)
	if len(s.hubs) != 1 || defaultHub.usedCount != 0 || len(defaultHub.used) != 0 {
		t.Fatal("expired room or replay state retained", len(s.hubs), defaultHub.usedCount)
	}
	fresh, done := s.publicHub(httptest.NewRecorder(), req)
	defer done()
	if fresh.serverID == old.ServerID {
		t.Fatal("recreated hub reused its instance identity")
	}
	if _, err := fresh.apply(p.member, p.key, "join-nonce", old); !errors.Is(err, ErrStale) {
		t.Fatal("recreated hub accepted a previous server identity", err)
	}
}

func TestConfigRequiresMutualIdentityAndBothCapabilities(t *testing.T) {
	db := &identityStore{member: store.Member{ID: "a", LoginID: "login_current", Enabled: true}}
	server := New(db, DefaultPolicy(), slog.New(slog.NewTextHandler(io.Discard, nil)), testOrigin)
	request := httptest.NewRequest("GET", "/v1/group/rooms/friends/config", nil)
	request.Header.Set("Authorization", "Bearer current-credential")
	config := httptest.NewRecorder()
	server.ServeHTTP(config, request)
	var response struct {
		Protocol       string        `json:"protocol"`
		Policy         v5.RoomPolicy `json:"identity_policy"`
		SmoothJoin     bool          `json:"smooth_join"`
		SmoothRotation bool          `json:"smooth_rotation"`
	}
	if config.Code != 200 || json.Unmarshal(config.Body.Bytes(), &response) != nil ||
		response.Protocol != Protocol || !response.SmoothJoin || !response.SmoothRotation ||
		response.Policy.Hash() != v5.MutualRoom(testOrigin, "friends").Hash() {
		t.Fatal("unexpected group configuration", config.Code, config.Body.String())
	}
}

func TestHTTPProofAndPublicOnlyContract(t *testing.T) {
	db := &identityStore{member: store.Member{ID: "a", LoginID: "login_current", Enabled: true}}
	server := New(db, DefaultPolicy(), slog.New(slog.NewTextHandler(io.Discard, nil)), testOrigin)
	key, private, _ := ed25519.GenerateKey(rand.Reader)
	binding := httpDevice.Binding(v5.MutualRoom(testOrigin, "friends"), store.AdmissionIdentity(db.member, testEntryID), base64.StdEncoding.EncodeToString(key))
	hub := server.hubs[store.DefaultRoomID]
	join := Request{RoomID: hub.roomID, EntryID: testEntryID, ServerID: hub.serverID, Operation: "join", SmoothJoin: true, SmoothRotation: true, Binding: &binding}
	body, _ := json.Marshal(join)
	stamp, nonce := strconv.FormatInt(time.Now().Unix(), 10), randomID()
	sign := func(nonce string, payload []byte) string {
		return v5.Sign(private, proofMessage(binding.Identity, hub.roomID, "action", stamp, nonce, payload))
	}
	signature := sign(nonce, body)
	request := func(token, nonce, proof string, payload []byte) *httptest.ResponseRecorder {
		r := httptest.NewRequest("POST", "/v1/group/rooms/friends/action", bytes.NewReader(payload))
		r.Header.Set("Authorization", "Bearer "+token)
		r.Header.Set("X-Chirp-Time", stamp)
		r.Header.Set("X-Chirp-Nonce", nonce)
		r.Header.Set("X-Chirp-Key", base64.StdEncoding.EncodeToString(key))
		r.Header.Set("X-Chirp-Signature", proof)
		w := httptest.NewRecorder()
		server.ServeHTTP(w, r)
		return w
	}
	send := func(payload []byte) *httptest.ResponseRecorder {
		nonce := randomID()
		return request("current-credential", nonce, sign(nonce, payload), payload)
	}
	if w := request("old-credential", nonce, signature, body); w.Code != 401 {
		t.Fatal("old login accepted")
	}
	if w := request("current-credential", nonce, "", body); w.Code != 403 {
		t.Fatal("missing proof accepted")
	}
	tampered := bytes.Replace(body, []byte(`"join"`), []byte(`"leave"`), 1)
	if w := request("current-credential", nonce, signature, tampered); w.Code != 403 {
		t.Fatal("tampered message accepted")
	}
	unknown := bytes.Replace(body, []byte(`"join"`), []byte(`"admit_unknown"`), 1)
	if w := send(unknown); w.Code != 400 {
		t.Fatal("unknown admission operation accepted", w.Code)
	}
	for _, operation := range []string{"join", "admit_prepare"} {
		for _, field := range []string{"smooth_rotation", "smooth_join"} {
			t.Run(operation+"_requires_"+field, func(t *testing.T) {
				for _, value := range []string{"", "false", "null"} {
					var fields map[string]json.RawMessage
					if err := json.Unmarshal(body, &fields); err != nil {
						t.Fatal(err)
					}
					fields["operation"], _ = json.Marshal(operation)
					delete(fields, field)
					if value != "" {
						fields[field] = json.RawMessage(value)
					}
					payload, _ := json.Marshal(fields)
					result := send(payload)
					if result.Code != 400 || len(hub.identities()) != 0 || hub.pending != nil || db.touches != 0 {
						t.Fatalf("%s=%q changed admission or coordination: %d %s", field, value, result.Code, result.Body.String())
					}
				}
			})
		}
	}
	t.Run("ordinary admission for empty room", func(t *testing.T) {
		payload := bytes.Replace(body, []byte(`"join"`), []byte(`"admit_prepare"`), 1)
		if w := send(payload); w.Code != 409 {
			t.Fatal("preparation requires a reservation even when an active entry exists", w.Code)
		}
		db.reserved = true
		w := send(payload)
		db.reserved = false
		var state Snapshot
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &state) != nil || state.JoinStatus != "fallback" ||
			state.Join != nil || len(hub.identities()) != 0 || db.touches != 0 {
			t.Fatal("first entrant must obtain an ordinary admission", w.Code, w.Body.String())
		}
	})
	w := request("current-credential", nonce, signature, body)
	if w.Code != 200 || w.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("valid join failed: %d %s", w.Code, w.Body.String())
	}
	for _, secret := range []string{"current-credential", "private_key", "media_key", "epoch_secret"} {
		if strings.Contains(w.Body.String(), secret) {
			t.Fatal("secret in public response")
		}
	}
	touches := db.touches
	if request("current-credential", nonce, signature, body).Code != 409 {
		t.Fatal("HTTP replay accepted")
	}
	if db.touches != touches {
		t.Fatal("replay renewed an abandoned admission")
	}
	for name, field := range map[string]string{
		"unknown":     `"media_key":"forbidden"`,
		"duplicate":   `"operation":"join"`,
		"wrong case":  `"SMOOTH_JOIN":true`,
		"wrong alias": `"smoothJoin":true`,
	} {
		t.Run(name, func(t *testing.T) {
			payload := []byte("{" + field + "," + string(body[1:]))
			if send(payload).Code != 400 || db.touches != touches {
				t.Fatal("accepted malformed signed fields")
			}
		})
	}
	t.Run("initial package requires epoch zero", func(t *testing.T) {
		var joined Snapshot
		if err := json.Unmarshal(w.Body.Bytes(), &joined); err != nil {
			t.Fatal(err)
		}
		base := joined.RoomID + "/" + joined.ServerID + "/" + joined.SessionID + "/" + strconv.FormatUint(joined.Generation, 10)
		for _, tc := range []struct {
			group string
			epoch uint64
			code  int
		}{{base + "/key/1", 1, 403}, {base, 0, 200}} {
			r := roundRequest(joined, "package")
			r.KeyEpoch, r.KeyPackage = tc.epoch, publicBlob(128)
			r.Offer = &v5.RoundProof{GroupID: tc.group, KeyEpoch: tc.epoch, PolicyHash: binding.PolicyHash,
				RosterHash: v5.RosterHash([]v5.EntryBinding{binding}), KeyPackageHash: v5.Hash(make([]byte, 128))}
			r.Offer.Signature = v5.Sign(private, r.Offer.Message())
			payload, _ := json.Marshal(r)
			if result := send(payload); result.Code != tc.code {
				t.Fatalf("epoch %d: %d %s", tc.epoch, result.Code, result.Body.String())
			}
		}
	})
	for _, path := range []string{"/internal/group/end", "/internal/group/remove"} {
		r := httptest.NewRequest("POST", path, strings.NewReader(`{"room_id":"friends"}`))
		w := httptest.NewRecorder()
		server.ServeHTTP(w, r)
		if w.Code != 404 {
			t.Fatal("internal HTTP control route remains exposed")
		}
	}
	if err := server.Send(context.Background(), "remove", "", db.member.ParticipantIdentity()); err != nil || len(server.hubs[store.DefaultRoomID].identities()) != 0 {
		t.Fatal("in-process removal failed", err)
	}
	joined := apply(t, server.hubs[store.DefaultRoomID], hubPeer{db.member, key}, Request{Operation: "join"})
	if err := server.Send(context.Background(), "end", "friends", ""); err != nil || len(server.hubs[store.DefaultRoomID].identities()) != 0 {
		t.Fatal("in-process end failed", err)
	}
	newCall := apply(t, server.hubs[store.DefaultRoomID], hubPeer{db.member, key}, Request{Operation: "join"})
	if joined.SessionID == newCall.SessionID {
		t.Fatal("control end reused the prior cryptographic session")
	}
}

func TestAuthorityFailureReturnsOnlyPausedBoundStateAndRoomProofsCannotCross(t *testing.T) {
	db := &identityStore{member: store.Member{ID: "a", LoginID: "login_current", Enabled: true}}
	server := New(db, DefaultPolicy(), slog.New(slog.NewTextHandler(io.Discard, nil)), testOrigin)
	server.hubs["room-2"] = newHub("room-2", DefaultPolicy(), testOrigin, nil)
	public, private, _ := ed25519.GenerateKey(rand.Reader)
	hub := server.hubs["friends"]
	peer := hubPeer{db.member, public}
	ready := complete(t, hub, peer)
	bindHTTPPeer(hub, peer)
	send := func(pathRoom string, req Request, signRoom string) *httptest.ResponseRecorder {
		t.Helper()
		body, _ := json.Marshal(req)
		stamp := strconv.FormatInt(time.Now().Unix(), 10)
		nonce := randomID()
		signature := ed25519.Sign(private, proofMessage(peer.identity(), signRoom, "action", stamp, nonce, body))
		r := httptest.NewRequest("POST", "/v1/group/rooms/"+pathRoom+"/action", bytes.NewReader(body))
		r.Header.Set("Authorization", "Bearer current-credential")
		r.Header.Set("X-Chirp-Time", stamp)
		r.Header.Set("X-Chirp-Nonce", nonce)
		r.Header.Set("X-Chirp-Key", base64.StdEncoding.EncodeToString(public))
		r.Header.Set("X-Chirp-Signature", base64.StdEncoding.EncodeToString(signature))
		w := httptest.NewRecorder()
		server.ServeHTTP(w, r)
		return w
	}
	wrong := Request{RoomID: "room-2", EntryID: testEntryID, ServerID: server.hubs["room-2"].serverID, Operation: "join", SmoothJoin: true, SmoothRotation: true}
	if w := send("room-2", wrong, "friends"); w.Code != 403 {
		t.Fatal("signature for another room accepted", w.Body.String())
	}
	db.authorityError = true
	paused := send("friends", roundRequest(ready, "snapshot"), "friends")
	var snapshot Snapshot
	if paused.Code != 200 || json.Unmarshal(paused.Body.Bytes(), &snapshot) != nil || snapshot.LeaseMS != 0 || db.touches != 0 {
		t.Fatal("authority failure renewed entry or media", paused.Body.String())
	}
	if w := send("room-2", wrong, "room-2"); w.Code != 503 || len(server.hubs["room-2"].identities()) != 0 {
		t.Fatal("unknown admission joined while authority offline")
	}
	db.authorityError = false
	hub.reconcile(map[string]bool{peer.identity(): true}, true)
	recovered := send("friends", roundRequest(ready, "snapshot"), "friends")
	if recovered.Code != 200 || json.Unmarshal(recovered.Body.Bytes(), &snapshot) != nil || snapshot.Generation <= ready.Generation || snapshot.LeaseMS != 0 || snapshot.Phase != "collecting" {
		t.Fatal("recovery reused a retired round", recovered.Body.String())
	}
	db.unavailable = true
	if w := send("friends", roundRequest(snapshot, "snapshot"), "friends"); w.Code != 409 || !strings.Contains(w.Body.String(), "ADMISSION_EXPIRED") {
		t.Fatal("revocation was treated as transient authority outage")
	}
}
