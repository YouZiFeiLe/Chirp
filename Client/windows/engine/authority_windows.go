package main

import (
	"context"
	"encoding/json"
	"errors"
	"maps"
	"net/http"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/authorization"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/group"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

type friend struct {
	ID      string   `json:"id"`
	Root    string   `json:"root"`
	Name    string   `json:"name"`
	Devices []string `json:"devices"`
}
type verificationScope struct {
	origin, key, device string
}

type authority struct {
	scope          verificationScope
	states         map[string]*verified
	until, updated int64
	friends        []friend
}

func (e *engine) refreshAuth(ctx context.Context, roots []string, enroll bool) error {
	err := e.refreshAuthSnapshot(ctx, roots, enroll, ticks())
	if r := e.room; r != nil && r.media != nil {
		switch {
		case signedOutError(err):
			r.media.pause()
			r.media.forceMute()
		case ticks() >= e.auth.until:
			r.media.pause()
		case slices.ContainsFunc(r.snap.Members, func(p group.Member) bool { return !e.trusted(p) }):
			r.media.pause()
			r.media.forceMute()
		}
	}
	return err
}

func (e *engine) readAuthBatch(ctx context.Context, roots []string, states map[string]*verified) error {
	d := e.account.Active
	req := authorization.SnapshotRequest{Origin: e.conn.origin, Nonce: b64(random(32)), Roots: roots, Device: &d.Device, SignedAt: time.Now().Unix()}
	req.Signature = d.sign(req.Message())
	pins := make(map[string]historyPins, len(roots))
	cursors := make(map[string]historyCursor, len(roots))
	for _, root := range roots {
		p, err := e.vault.knownHead(req.Origin, root)
		if err != nil {
			return err
		}
		pins[root] = p
		if v := e.auth.states[root]; v != nil && v.Root == root && v.canResume(p) {
			cursors[root] = v.cursor()
		}
	}
	var headers http.Header
	if len(cursors) == len(roots) && !e.vault.dirty {
		data, err := json.Marshal(cursors)
		if err != nil {
			return err
		}
		value := b64(data)
		if len(value) > 2048 {
			return invalid
		}
		headers = http.Header{cursorHeader: {value}}
	}
	var envelope snapshotEnvelope
	status, err := request(ctx, "authorizationSnapshot", http.MethodPost, e.conn.authorizationEndpoint("snapshot"), req, "", headers, &envelope, 9<<20)
	if status == http.StatusConflict {
		return errHistoryChanged
	}
	if err != nil {
		return err
	}
	if status != http.StatusOK {
		return invalid
	}
	snap, err := verifiedSnapshot(envelope, e.trustKey, req, headers != nil)
	if err != nil {
		return err
	}
	// With cursors, the service sends a full batch only if a reader's view changed.
	viewChanged := false
	for _, a := range snap.Accounts {
		v, err := verifyHistory(req, a, snap.IssuedAt, pins[a.Root], e.auth.states[a.Root], e.session.Member.ID)
		if err != nil {
			return err
		}
		if a.Root == d.Device.AccountKey && v.Revoked[d.Device.LeafKey()] {
			return e.denyLocalDevice(v)
		}
		if cursors[a.Root].Private != v.private {
			viewChanged = true
		}
		states[a.Root] = v
	}
	if headers != nil && envelope.Kind == nil && !viewChanged {
		return invalid
	}
	return nil
}

var errHistoryChanged = errors.New("IDENTITY_HISTORY_CHANGED")
var errRevocationSave = errors.New("REVOCATION_SAVE_FAILED")

func (a *storedAccount) pin(root string, next checkpoint) bool {
	if current, exists := a.Heads[root]; exists && current == next {
		return false
	}
	if a.Heads == nil {
		a.Heads = make(map[string]checkpoint)
	}
	a.Heads[root] = next
	return true
}

// Keep the denial effective in memory if the atomic DPAPI write needs a retry.
// The caller can finish sign-out only once the checkpoint and marker are durable.
func (e *engine) denyLocalDevice(own *verified) error {
	e.auth = authority{}
	if r := e.room; r != nil && r.media != nil {
		r.media.pause()
		r.media.forceMute()
	}
	if files := e.fileScope.Load(); files != nil {
		files.revoke()
	}
	changed := e.account.Friends != nil
	e.account.Friends = nil
	if own != nil {
		key := e.account.Active.Device.LeafKey()
		if e.account.Denied == nil {
			e.account.Denied = make(map[string]bool)
		}
		e.account.Denied[key] = true
		e.account.pin(own.Root, own.checkpoint())
		e.account.SocialHead = own.socialHead
		changed = true
	}
	if changed || e.vault.dirty {
		if err := e.vault.save(); err != nil {
			if own != nil && e.notify != nil {
				e.notify("authorizationError", errRevocationSave.Error())
			}
			return errRevocationSave
		}
	}
	return errDeviceRevoked
}

func (e *engine) refreshAuthSnapshot(ctx context.Context, roots []string, enroll bool, start int64) error {
	e.auth.until = 0
	if e.account == nil || e.session == nil || e.account.Active == nil {
		return errSessionExpired
	}
	d := e.account.Active.Device
	if e.account.Denied[d.LeafKey()] {
		return e.denyLocalDevice(nil)
	}
	scope := verificationScope{e.conn.origin, e.trustKey, d.Hash()}
	if scope.device != e.session.Device.Hash() {
		e.auth = authority{}
		return invalid
	}
	if e.auth.scope != scope {
		e.auth = authority{scope: scope}
	}
	roots = append(slices.Clone(roots), d.AccountKey)
	if p := e.account.Pending; p != nil {
		roots = append(roots, p.FriendKey)
	}
	slices.Sort(roots)
	roots = slices.Compact(roots)
	deadline := start + 60000
	for {
		states := make(map[string]*verified, len(roots))
		for batch := range slices.Chunk(roots, 2) {
			if ticks() >= deadline {
				return invalid
			}
			if err := e.readAuthBatch(ctx, batch, states); err != nil {
				return err
			}
		}
		own := states[d.AccountKey]
		if own == nil || ticks() >= deadline {
			return invalid
		}
		now := time.Unix(max(own.issued, time.Now().Unix()), 0)
		active := own.Active(d, now)
		if !active && (!enroll || own.Devices[d.LeafKey()].LeafKey() != "" || d.Validate(now) != nil) {
			e.auth = authority{}
			return errDeviceRevoked
		}
		confirmedRevoke, err := e.saveAuthHistory(ctx, states, own, active)
		if err != nil {
			return err
		}
		// These verified prefixes can be used to confirm an append. No lease is
		// published until the last required read and save have both succeeded.
		e.auth = authority{scope: scope, states: states}
		if ticks() >= deadline {
			return invalid
		}
		if !active {
			enroll = false
			if err := e.appendEvent(ctx, own, "enroll", "", nil); err != nil {
				return err
			}
			continue
		}
		if e.blocked(e.session.Member.ID, d.AccountKey, d.LeafKey()) {
			return errDeviceRevoked
		}
		e.auth.friends = e.account.Friends
		if confirmedRevoke != "" {
			if key, err := routeKey(confirmedRevoke); err == nil {
				_ = e.api(ctx, "DELETE", "v1/identity/devices/"+key, nil, nil)
			}
		}
		if target := e.account.PendingRevocation; target != "" {
			if err := e.appendEvent(ctx, own, "revoke", target, nil); err != nil {
				return err
			}
			continue
		}
		if p := e.account.Pending; p != nil {
			p.Version, p.PreviousHash, p.Signer = own.socialHead.Version+1, own.socialHead.Hash, d
			p.Signature = e.account.Active.sign(p.Message())
			if err := e.vault.save(); err != nil {
				return err
			}
			if err := e.appendEvent(ctx, own, "social", "", p); err != nil {
				return err
			}
			continue
		}
		if ticks() >= deadline || !own.Active(d, time.Unix(max(own.issued, time.Now().Unix()), 0)) {
			return invalid
		}
		e.auth.until, e.auth.updated = deadline, start
		return nil
	}
}

// Store the accepted heads together with the private view and offline intents
// derived from them. An unenrolled reader only pins its public history.
func (e *engine) saveAuthHistory(ctx context.Context, states map[string]*verified, own *verified, active bool) (string, error) {
	before := *e.account
	next := before
	var changed bool
	var confirmedRevoke string
	if active {
		if !own.private {
			return "", invalid
		}
		var blocked []store.BlacklistEntry
		if err := e.api(ctx, "GET", "v1/identity/blacklist", nil, &blocked); err != nil {
			return "", err
		}
		changed = e.vault.acceptBlacklist(e.conn.origin, blocked)
		if p := next.Pending; p != nil && slices.ContainsFunc(own.Social, func(ev identity.SocialEvent) bool { return ev.Hash() == p.Hash() }) {
			next.Pending = nil
			changed = true
		}
		friends := own.friends
		if p := next.Pending; p != nil && (p.Operation == "untrust" || p.Operation == "remove_friend") {
			friends = applySocial(cloneFriends(friends), *p)
		}
		if own.socialHead != next.SocialHead || !reflect.DeepEqual(friends, next.Friends) {
			next.SocialHead, next.Friends = own.socialHead, friends
			changed = true
		}
		if target := next.PendingRevocation; target != "" && own.Revoked[target] {
			confirmedRevoke, next.PendingRevocation = target, ""
			changed = true
		}
	}
	next.Heads = maps.Clone(before.Heads)
	for root, v := range states {
		if next.pin(root, v.checkpoint()) {
			changed = true
		}
	}
	if changed || e.vault.dirty {
		*e.account = next
		if err := e.vault.save(); err != nil {
			*e.account = before
			return "", err
		}
	}
	return confirmedRevoke, nil
}

func applySocial(result []friend, v identity.SocialEvent) []friend {
	i := slices.IndexFunc(result, func(f friend) bool { return f.ID == v.FriendID && f.Root == v.FriendKey })
	switch v.Operation {
	case "remove_friend":
		if i >= 0 {
			result = slices.Delete(result, i, i+1)
		}
	case "untrust":
		if i >= 0 {
			result[i].Devices = slices.DeleteFunc(result[i].Devices, func(s string) bool { return s == v.DeviceKey })
		}
	case "friend", "trust":
		if i < 0 {
			result = append(result, friend{v.FriendID, v.FriendKey, v.Name, []string{}})
			i = len(result) - 1
		} else if v.Operation == "friend" {
			result[i].Name = v.Name
		}
		if v.Operation == "trust" && !slices.Contains(result[i].Devices, v.DeviceKey) {
			result[i].Devices = append(result[i].Devices, v.DeviceKey)
		}
	}
	return result
}
func (e *engine) appendEvent(ctx context.Context, v *verified, op, target string, social *identity.SocialEvent) error {
	d := e.account.Active
	ev := authorization.Event{Origin: e.conn.origin, Version: v.Version + 1, PreviousHash: v.Head, Operation: op, Signer: d.Device, TargetKey: target, Social: social}
	ev.Signature = d.sign(ev.Message())
	status, err := request(ctx, "authorizationAppend", "POST", e.conn.authorizationEndpoint("append"), ev, "", nil, nil, 65536)
	if err == nil && status != 204 {
		return invalid
	}
	return err
}
func (e *engine) authorized(id string, d identity.Device) bool {
	a := e.auth.states[d.AccountKey]
	if a == nil || ticks() >= e.auth.until || !a.Active(d, time.Unix(max(a.issued, time.Now().Unix()), 0)) {
		return false
	}
	return !e.blocked(id, d.AccountKey, d.LeafKey())
}
func (e *engine) blocked(id, root, key string) bool {
	state := e.auth.states[root]
	return e.account.Denied[key] || state != nil && state.Revoked[key] || e.vault.blacklisted(e.conn.origin, id, root, key)
}

func (v *vault) blacklisted(origin, id, root, key string) bool {
	return slices.ContainsFunc(v.Blacklists[origin], func(b store.BlacklistEntry) bool {
		return b.Kind == "account" && (b.Subject == id || b.AccountKey == root) || b.Kind == "device" && b.Subject == key
	})
}
func (e *engine) trusted(p group.Member) bool {
	self := ""
	if e.room != nil {
		self = e.room.join.Identity
	}
	return e.trustedFor(p, self)
}
func (e *engine) trustedFor(p group.Member, self string) bool {
	if p.Binding == nil {
		return false
	}
	id, _, _ := strings.Cut(p.Identity, ".")
	d := p.Binding.Device
	if !e.authorized(id, d) {
		return false
	}
	if p.Identity == self {
		return true
	}
	return slices.ContainsFunc(e.auth.friends, func(f friend) bool {
		return f.ID == id && f.Root == d.AccountKey && slices.Contains(f.Devices, d.LeafKey())
	})
}
func (e *engine) authHash(roots []string) string {
	slices.Sort(roots)
	var fields []string
	for _, root := range slices.Compact(roots) {
		v := e.auth.states[root]
		fields = append(fields, root, strconv.FormatInt(v.Version, 10), v.Head)
	}
	return identity.Hash(identity.Message("Chirp approved authorization v5", fields...))
}
func (e *engine) social(ctx context.Context, op, id, root, key, name string) error {
	if e.account.Pending != nil {
		return errors.New("SOCIAL_SYNC_PENDING")
	}
	if (op == "friend" || op == "trust") && e.blocked(id, root, key) {
		return errors.New("PEER_IDENTITY_BLOCKED")
	}
	head := e.account.SocialHead
	ev := identity.SocialEvent{Origin: e.conn.origin, AccountID: e.session.Member.ID, Version: head.Version + 1, PreviousHash: head.Hash, Operation: op, FriendID: id, FriendKey: root, DeviceKey: key, Name: name, Signer: e.session.Device}
	ev.Signature = e.account.Active.sign(ev.Message())
	if err := ev.Validate(time.Now()); err != nil {
		return err
	}
	e.account.Pending = &ev
	removal := op == "untrust" || op == "remove_friend"
	if removal {
		e.account.Friends = applySocial(cloneFriends(e.account.Friends), ev)
		e.auth.friends = e.account.Friends
	}
	if e.room != nil {
		e.room.media.pause()
		if removal && slices.ContainsFunc(e.room.snap.Members, func(p group.Member) bool {
			return memberID(p.Identity) == id && p.Binding != nil && p.Binding.Device.AccountKey == root && (key == "" || key == p.Binding.Device.LeafKey())
		}) {
			e.room.media.forceMute()
		}
		e.room.broadcastAt = 0
	}
	if err := e.vault.save(); err != nil {
		return err
	}
	err := e.refreshAuth(ctx, e.roomRoots(), true)
	if removal && temporarilyUnavailable(err) {
		return nil
	}
	return err
}
func (e *engine) refreshAmbient(ctx context.Context) error {
	if e.session == nil {
		return nil
	}
	return e.refreshAuth(ctx, e.roomRoots(), true)
}
func (e *engine) registeredDevices(ctx context.Context) (obj, error) {
	err := e.refreshAuth(ctx, e.roomRoots(), true)
	own := e.auth.states[e.session.Device.AccountKey]
	if err != nil && (own == nil || !temporarilyUnavailable(err)) {
		return nil, err
	}
	var labels []store.RegisteredDevice
	_ = e.api(ctx, "GET", "v1/identity/devices", nil, &labels)
	devices := make([]store.RegisteredDevice, 0, len(own.Devices))
	for key, d := range own.Devices {
		record := store.RegisteredDevice{DeviceKey: key, AccountID: e.session.Member.ID, AccountKey: own.Root, Device: d, Revoked: own.Revoked[key]}
		for _, label := range labels {
			if label.Device.Hash() == d.Hash() && label.AccountID == record.AccountID {
				record.Name, record.Platform, record.CreatedAt, record.LastLoginAt = label.Name, label.Platform, label.CreatedAt, label.LastLoginAt
				break
			}
		}
		devices = append(devices, record)
	}
	slices.SortFunc(devices, func(a, b store.RegisteredDevice) int { return strings.Compare(a.DeviceKey, b.DeviceKey) })
	return obj{"current": e.session.Device.LeafKey(), "root": own.Root, "canEnroll": e.canEnroll(), "devices": devices, "pendingRevocation": e.account.PendingRevocation}, nil
}
