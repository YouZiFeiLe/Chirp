package main

import (
	"maps"
	"slices"
	"strconv"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/authorization"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
)

type verified struct {
	*authorization.State
	issued, acceptedAt int64
	receipt            string
	private, full      bool
	socialHead         checkpoint
	friends            []friend
	checked            map[int64]checkpoint
}

func (v *verified) checkpoint() checkpoint {
	return checkpoint{Version: v.Version, Hash: v.Head, Receipt: v.receipt}
}

func (v *verified) cursor() historyCursor {
	return historyCursor{Version: v.Version, Receipt: v.receipt, Private: v.private}
}

func (p checkpoint) accepts(actual checkpoint) bool {
	return p.Version == actual.Version && p.Hash == actual.Hash && (p.Receipt == "" || p.Receipt == actual.Receipt)
}

func (v *verified) canResume(pins historyPins) bool {
	if v == nil || len(pins.versions) == 0 || pins.head != v.checkpoint() || v.private && !v.full || !v.private && len(v.Social) != 0 {
		return false
	}
	for version, pin := range pins.versions {
		if version < v.Version && !pin.accepts(v.checked[version]) {
			return false
		}
	}
	return true
}

func cloneFriends(friends []friend) []friend {
	clone := slices.Clone(friends)
	for i := range clone {
		clone[i].Devices = slices.Clone(friends[i].Devices)
	}
	return clone
}

func (v *verified) clone() *verified {
	next := *v
	state := *v.State
	state.Devices = maps.Clone(state.Devices)
	state.Revoked = maps.Clone(state.Revoked)
	state.Social = slices.Clone(state.Social)
	next.State = &state
	next.friends = cloneFriends(v.friends)
	return &next
}

func nextReceipt(previous, eventHash string, acceptedAt int64) string {
	return identity.Hash(identity.Message("Chirp authorization receipt v5", previous, eventHash, strconv.FormatInt(acceptedAt, 10)))
}

func (v *verified) apply(origin, accountID string, record authorization.Record, issued int64) error {
	ev := record.Event
	at := time.Unix(record.AcceptedAt, 0)
	if record.AcceptedAt <= 0 || record.AcceptedAt < v.acceptedAt || record.AcceptedAt > issued || ev.Origin != origin {
		return invalid
	}
	if ev.Operation == "social" && ev.Social == nil {
		// The outer signature binds precisely the digest used as the next social head.
		if _, ok := identity.Bytes(ev.SocialHash, 32); !ok || ev.TargetKey != "" || ev.Signer.AccountKey != v.Root ||
			ev.Version != v.Version+1 || ev.Version > authorization.MaxOrdinaryRecords || ev.PreviousHash != v.Head ||
			!v.Active(ev.Signer, at) || !identity.Verify(ev.Signer.LeafKey(), ev.Signature, ev.Message()) {
			return invalid
		}
		v.Version, v.Head = ev.Version, ev.Hash()
		v.full = false
		v.socialHead = checkpoint{Version: v.socialHead.Version + 1, Hash: ev.SocialHash}
	} else {
		if err := v.Apply(ev, at); err != nil {
			return err
		}
		if social := ev.Social; social != nil {
			if !v.full || social.AccountID != accountID {
				return invalid
			}
			v.socialHead = checkpoint{Version: social.Version, Hash: social.Hash()}
			v.friends = applySocial(v.friends, *social)
		}
	}
	v.receipt = nextReceipt(v.receipt, v.Head, record.AcceptedAt)
	v.acceptedAt = record.AcceptedAt
	return nil
}

func verifyHistory(req authorization.SnapshotRequest, a snapshotAccount, issued int64, pins historyPins, prior *verified, accountID string) (*verified, error) {
	if _, ok := identity.Bytes(a.Root, 32); !ok || issued <= 0 || prior != nil && (prior.Root != a.Root || issued < prior.issued) {
		return nil, invalid
	}
	var v *verified
	if a.Base != nil {
		if !prior.canResume(pins) || a.Head == nil || *a.Base != prior.cursor() || a.Head.Private != a.Base.Private ||
			a.Head.Version < a.Base.Version || a.Head.Version > authorization.MaxRecords || int64(len(a.Records)) != a.Head.Version-a.Base.Version {
			return nil, invalid
		}
		v = prior.clone()
	} else {
		count := int64(len(a.Records))
		if count > authorization.MaxRecords || count < pins.head.Version || prior != nil && count < prior.Version {
			return nil, invalid
		}
		v = &verified{State: &authorization.State{Root: a.Root, Devices: map[string]identity.Device{}, Revoked: map[string]bool{}}, full: true, friends: []friend{}}
	}
	for _, record := range a.Records {
		ev := record.Event
		if ev.Operation == "social" && ev.Social != nil && (req.Device == nil || req.Device.AccountKey != a.Root) {
			return nil, invalid
		}
		if a.Base != nil && ev.Operation == "social" && (ev.Social != nil) != a.Base.Private {
			return nil, invalid
		}
		if err := v.apply(req.Origin, accountID, record, issued); err != nil {
			return nil, err
		}
		if pin, ok := pins.versions[v.Version]; ok && !pin.accepts(v.checkpoint()) {
			return nil, invalid
		}
		if prior != nil && prior.Version == v.Version && prior.checkpoint() != v.checkpoint() {
			return nil, invalid
		}
	}
	v.private = req.Device != nil && req.Device.AccountKey == a.Root && v.Active(*req.Device, time.Unix(issued, 0))
	if v.private && !v.full || !v.private && len(v.Social) != 0 || a.Head != nil && v.cursor() != *a.Head {
		return nil, invalid
	}
	v.issued, v.checked = issued, pins.versions
	return v, nil
}
