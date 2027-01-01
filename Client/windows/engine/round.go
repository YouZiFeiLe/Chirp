//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"context"
	"errors"

	"github.com/fxamacker/cbor/v2"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/group"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

type link struct {
	initiated, done bool
	flight          int
	out, early      []byte
	received        map[int][]byte
}
type candidate struct {
	confirmation
	sending                                                                          string
	session                                                                          []byte
	name, kind, base                                                                 string
	round                                                                            []byte
	revision                                                                         uint64
	end                                                                              int64
	roster                                                                           []store.Place
	peers                                                                            map[string]peer
	links                                                                            map[string]*link
	started, offered, consented, built, published, ready, checked, accepted, aborted bool
	trustBoxes                                                                       [][]byte
	pinned, uncertain                                                                bool
	scopeHash                                                                        []byte
	haveConsents, retryStep                                                          bool
	consents, input                                                                  []byte
	packages                                                                         [][]byte
	consentPrepared                                                                  bool
	offer, packageData, consentRow, welcome, hash, readyRow, tags                    []byte
}

func newCandidate(s *group.State, target []store.Place) *candidate {
	return &candidate{
		session: bytes.Clone(s.Session), name: s.Candidate, kind: s.CandidateKind, base: s.Base, round: key(s.Candidate), revision: s.Revision,
		roster: target, peers: map[string]peer{}, links: map[string]*link{},
	}
}

// Immutable identifying fields. The actor replaces rosters and sessions,
// never mutates them in place. Storage work receives no live candidate.
type candidateScope struct {
	session          []byte
	name, kind, base string
	revision         uint64
	roster           []store.Place
	checked          bool
}

func (c *candidate) scope() candidateScope {
	return candidateScope{c.session, c.name, c.kind, c.base, c.revision, c.roster, c.checked}
}

func (c *candidate) preparing(s *group.State, target []store.Place) bool {
	return c.scope().matches(s, target)
}

func (c candidateScope) matches(s *group.State, target []store.Place) bool {
	return bytes.Equal(c.session, s.Session) && c.name == s.Candidate && c.kind == s.CandidateKind && c.base == s.Base && c.revision == s.Revision &&
		sameRoster(c.roster, target) && (!c.checked || s.VerifyReady)
}
func (r *admission) trustsCandidate(c *candidate) bool {
	if c.aborted || r.ctx.Err() != nil || r.next != c || r.l.active.Load() != r {
		return false
	}
	d := r.l.auth.Load()
	for _, p := range c.roster {
		v, ok := r.authorized(d, p)
		if !ok {
			return false
		}
		if p.Entry == r.entry {
			continue
		}
		old, frozen := c.peers[p.Entry]
		if !frozen || !v.same(old.friend) || !bytes.Equal(old.bundle, v.bundle) || c.pinned && !d.pinned(old) {
			return false
		}
	}
	return true
}
func (r *admission) abandon() {
	c := r.next
	if c == nil {
		return
	}
	r.cancelCandidateWork()
	if c.started {
		_ = r.l.t.core.run(discard, c.round)
		for entry := range c.links {
			// A third flight in transit cannot be treated as a reusable link.
			if r.links[entry] == nil {
				_ = r.l.t.core.run(removeEntry, key(entry))
			}
		}
	}
	r.gate.Lock()
	if r.replacing != nil && r.replacing.round == c.name {
		r.replacing = nil
	}
	r.gate.Unlock()
	r.next = nil
}

// The same status can also carry LOGIN_EXPIRED or DENIED. Only a failure
// local to a preparation step can leave the existing call running.
func temporaryRoundError(err error) bool {
	var response *serviceError
	if !errors.As(err, &response) {
		return !errors.Is(err, context.Canceled) && (transient(err) || errors.Is(err, busy))
	}
	switch response.status {
	case 409, 429, 503:
		switch response.code {
		case "CONFLICT", busy, "MAINTENANCE", "INTERNAL", "REQUEST_FAILED":
			return true
		}
	}
	return false
}

func conflictingStep(err error) bool {
	return status(err, 409) && errors.Is(err, failure("CONFLICT"))
}

func (r *admission) failedCandidate(err error) error {
	c := r.next
	if c == nil || c.accepted || c.sent() || c.checked && c.kind != "rotate" && (c.kind != "add" || err != changed && err != invalid) || r.ctx.Err() != nil {
		return err
	}
	if c.aborted {
		return nil
	}
	temporary := temporaryRoundError(err)
	if c.kind != "add" {
		// A busy first admission or rebuild may still be pending. Wait for
		// the next state / heartbeat without regenerating an offer or consent.
		if temporary && (status(err, 409) || status(err, 429)) && (c.kind == "first" || c.kind == "rebuild") {
			return nil
		}
		if c.kind != "rotate" || !temporary && err != invalid && err != reportInvalid {
			return err
		}
		r.gate.Lock()
		current := r.allowed() && r.live.name == c.base && sameRoster(r.live.members, c.roster)
		r.gate.Unlock()
		if !current {
			return err
		}
	} else {
		if !temporary && !errors.Is(err, invalid) && err != changed && err != trustFull && err != trustChanged && err != reportInvalid &&
			!(status(err, 403) && errors.Is(err, denied)) {
			return err
		}
		if err := r.checkFormal(r.current); err != nil {
			return err
		}
	}
	r.abandon()
	c.confirmation = confirmation{}
	c.aborted = true
	c.started = false
	r.next = c
	// Only the relay schedules the next attempt. An abort is defined for
	// addition only, and can never change the current media permit.
	if c.kind != "add" {
		return nil
	}
	if v := r.view.Load(); v != nil {
		r.view.Store(v.withFailedAddition())
	}
	if err == trustFull || err == trustChanged || err == reportInvalid || err == changed {
		r.notify("warning", obj{"error": errorCode(err)})
	}
	r.abortAddition(c)
	return nil
}

// Serialize outgoing flights, retaining exactly the same target and data on
// the one allowed busy retry. Only a successful acknowledgement can consume
// a peer's early response, even if the next event has already arrived.
func (r *admission) pairSend(c *candidate, entry string, l *link) error {
	c.sending = entry
	flight := l.flight
	q := group.Request{Session: c.session, Peer: entry, Flight: flight, Data: l.out}
	return r.prepareStep(c, "pair", q, nil, func() error {
		if c.sending != entry || l.flight != flight {
			return changed
		}
		c.sending = ""
		l.done = flight == 3
		l.flight, l.out = 0, nil
		if l.early == nil {
			return nil
		}
		data := l.early
		l.early = nil
		return r.exchangePair(c, group.Event{From: entry, Flight: flight + 1, Data: data})
	})
}
func (r *admission) exchangePair(c *candidate, e group.Event) error {
	if c.aborted {
		return nil
	}
	l := c.links[e.From]
	p, ok := c.peers[e.From]
	if l == nil || !ok || !c.started || e.From == r.entry || len(e.Data) == 0 || len(e.Data) > 4096 || e.Flight < 1 || e.Flight > 3 || l.initiated != (e.Flight == 2) {
		return changed
	}
	if old := l.received[e.Flight]; old != nil {
		if !bytes.Equal(old, e.Data) {
			return changed
		}
		return nil
	}
	if l.done || c.checked || e.Flight == 3 && l.received[1] == nil {
		return invalid
	}
	if l.flight != 0 {
		// An early reply is bounded to the immediate successor of the
		// sole outstanding flight. Never hand it to the native core yet.
		if c.sending != e.From || e.Flight != l.flight+1 {
			return invalid
		}
		if l.early != nil && !bytes.Equal(l.early, e.Data) {
			return changed
		}
		if l.early == nil {
			l.early = bytes.Clone(e.Data)
		}
		return nil
	}
	l.received[e.Flight] = e.Data
	var out []byte
	var err error
	switch e.Flight {
	case 1:
		out, err = r.l.t.core.call(pairReply, c.round, key(e.From), p.bundle, r.l.own.Secret[96:], e.Data)
	case 2, 3:
		out, err = r.l.t.core.call(pairFinish, c.round, key(e.From), e.Data)
	}
	if err != nil {
		return err
	}
	if e.Flight == 3 {
		if len(out) != 0 {
			return invalid
		}
		l.done = true
		return nil
	}
	if len(out) == 0 || e.Flight == 2 && len(out) != 80 {
		return invalid
	}
	l.flight = e.Flight + 1
	l.out = out
	return nil
}
func (r *admission) progress() error {
	c := r.next
	if c == nil || c.aborted || c.accepted || r.preparation != nil || r.confirmation != nil || r.retry != nil {
		return nil
	}
	if err := r.advance(c); err != nil {
		return r.failedCandidate(err)
	}
	return nil
}
func (r *admission) advance(c *candidate) error {
	if !r.trustsCandidate(c) {
		return changed
	}
	core := r.l.t.core
	if !c.started {
		c.end = ticks() + 120000
		roster := r.identityRows(c)
		for _, m := range c.roster {
			if m.Entry == r.entry || r.links[m.Entry] != nil {
				continue
			}
			c.links[m.Entry] = &link{initiated: bytes.Compare(r.l.own.ID, m.Device) < 0, received: map[int][]byte{}}
		}
		revision := c.revision
		var base any
		switch c.kind {
		case "first", "add":
			// Joining members cannot see the old round. Existing members
			// still check the actual base in validateState and validSwitch.
			revision++
		case "rotate":
			base = key(c.base)
		case "rebuild":
		default:
			return invalid
		}
		c.scopeHash = r.scopeHash(c.session, revision, roster)
		if e := core.run(roundStart, c.round, pack(roster), array(c.kind, base, revision)); e != nil {
			return e
		}
		c.started = true
		for entry, l := range c.links {
			if !l.initiated {
				continue
			}
			out, e := core.call(pairStart, c.round, key(entry), c.peers[entry].bundle, r.l.own.Secret[96:])
			if e != nil {
				return e
			}
			l.flight = 1
			l.out = out
		}
	}
	if c.end <= ticks() {
		return stale
	}
	if c.sending != "" {
		return r.pairSend(c, c.sending, c.links[c.sending])
	}
	complete := true
	for entry, l := range c.links {
		if l.flight != 0 {
			return r.pairSend(c, entry, l)
		}
		complete = complete && l.done
	}
	if !complete {
		return nil
	}
	creator := c.roster[0].Entry == r.entry
	var empty group.Request
	if !c.offered {
		if c.offer == nil {
			b, e := core.call(prepare, c.round, key(c.roster[0].Entry))
			if e != nil {
				return e
			}
			var raw cbor.RawMessage
			if fields(b, &raw, &c.packageData) != nil {
				return invalid
			}
			c.offer = raw
		}
		return r.prepareStep(c, "offer", group.Request{Data: c.offer, Package: c.packageData}, nil, func() error {
			c.offered = true
			return nil
		})
	}
	if !c.consentPrepared {
		var offers [][][]byte
		return r.prepareStep(c, "offers", empty, &offers, func() error {
			if len(offers) != len(c.roster) {
				return invalid
			}
			for i, row := range offers {
				if len(row) != 4 || hx(row[0]) != c.roster[i].Entry || c.roster[i].Entry == r.entry && !bytes.Equal(pack(row), c.offer) {
					return changed
				}
			}
			row, e := core.call(consent, c.round, pack(offers))
			if e != nil {
				return e
			}
			// A solo consent can be nil. Never generate it twice.
			c.consentRow, c.consentPrepared = row, true
			return nil
		})
	}
	if !c.consented {
		return r.prepareStep(c, "consent", group.Request{Data: c.consentRow}, nil, func() error {
			c.consented = true
			return nil
		})
	}
	if !c.built {
		if !c.haveConsents {
			var tags []byte
			return r.prepareStep(c, "consents", empty, &tags, func() error {
				if len(tags) != 32*(len(c.roster)-1) {
					return invalid
				}
				c.consents, c.haveConsents = tags, true
				return nil
			})
		}
		if creator {
			if c.packages == nil {
				c.packages = make([][]byte, 0, len(c.roster)-1)
			}
			if i := len(c.packages) + 1; i < len(c.roster) {
				var pkg []byte
				return r.prepareStep(c, "packages", group.Request{Peer: c.roster[i].Entry}, &pkg, func() error {
					if len(pkg) == 0 || len(pkg) > 32768 {
						return invalid
					}
					c.packages = append(c.packages, pkg)
					return nil
				})
			}
			c.input = pack(c.packages)
		} else if c.input == nil {
			var welcome []byte
			return r.prepareStep(c, "welcome", empty, &welcome, func() error {
				if len(welcome) == 0 || len(welcome) > 256<<10 {
					return invalid
				}
				c.input = welcome
				return nil
			})
		}
		if !r.trustsCandidate(c) {
			return changed
		}
		b, e := core.call(build, c.round, c.consents, c.input)
		c.consents, c.input, c.packages = nil, nil, nil
		if e != nil {
			return e
		}
		if fields(b, &c.welcome, &c.hash, &c.readyRow) != nil || len(c.hash) != 48 || len(c.readyRow) != 32*(len(c.roster)-1) {
			return invalid
		}
		c.built = true
	}
	if !c.pinned {
		batch, err := r.freezePins(c)
		if err != nil {
			return err
		}
		return r.runPreparation(c, "pin", func(ctx context.Context) error {
			_, err := r.persistPins(ctx, batch)
			return err
		}, func() error {
			c.pinned = true
			return nil
		})
	}
	if c.trustBoxes == nil {
		if err := r.setCandidateTrust(c); err != nil {
			return err
		}
		boxes, e := core.call(trustReady, c.round)
		if e != nil {
			return e
		}
		if unpack(boxes, &c.trustBoxes) != nil || !validTrustBoxes(c.trustBoxes, len(c.roster)-1, false) {
			return reportInvalid
		}
	}
	if creator && !c.published {
		return r.prepareStep(c, "publish", group.Request{Data: c.welcome}, nil, func() error {
			c.published = true
			return nil
		})
	}
	if !c.ready {
		return r.prepareStep(c, "ready", group.Request{Hash: c.hash, Data: c.readyRow}, nil, func() error {
			c.ready = true
			return nil
		})
	}
	if !r.current.VerifyReady {
		return nil
	}
	return r.confirm(c)
}

func uncertainAccept(err error) bool {
	var response *serviceError
	return temporaryRoundError(err) || errors.As(err, &response) && response.status >= 500 && response.status < 600
}
