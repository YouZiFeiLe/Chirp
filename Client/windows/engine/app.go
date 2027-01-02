//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"time"
)

// The control loop is the sole owner of account selection, enrollment,
// login, confirmations and room transitions. Network readers publish immutable
// projections. The audio path can always mute without waiting for a slow RPC.
type application struct {
	log             *clientLog
	clock           *networkClock
	dir, cache      string
	protect         protection
	transport       func() *http.Transport
	media           func() roomMedia
	notify          eventSink
	v               *vault
	site, proposal  *site
	t               *tunnel
	l               *login
	enroll          *enrollment
	plan            *roomPlan
	visit           *roomVisit
	sas             *ceremony
	admin           *adminIntent
	resume          *continuity
	room            atomic.Pointer[admission]
	sequence        int64
	attemptedLaunch bool
}
type continuity struct {
	account, device string
	previous        []byte
	next, regular   int64
	attempts        int
	expired         bool
}

func newApplication(dir string, p protection, notify eventSink) *application {
	e := &application{dir: dir, clock: newNetworkClock(), cache: filepath.Join(dir, "Transfers"), protect: p, notify: notify, transport: outerTransport, media: func() roomMedia { return newRTC() }}
	e.v, _ = loadVault(dir, p)
	if cleanTransfers(e.cache) != nil {
		notify("warning", obj{"error": cacheFailed})
	}
	return e
}

func (e *application) state() obj {
	// This component is single-writer. The UI may receive a timed event
	// while resuming an earlier task on its dispatcher.
	e.sequence++
	if e.v == nil {
		return obj{"corrupt": true, "sequence": e.sequence}
	}
	v := e.v
	db := v.snapshot()
	out := obj{"sequence": e.sequence, "clock": e.clock.read().view(), "locked": db == nil, "hello": len(v.wrapped) > 0}
	if db == nil {
		return out
	}
	if db.Launch != nil {
		out["restore"] = db.Launch.Enabled
	}
	if e.site != nil {
		s := *e.site
		scope := s.scope()
		out["site"] = s.view()
		out["scope"] = scope
		if e.l == nil && e.resume == nil {
			out["accounts"] = db.accountChoices(scope)
			out["pickup"] = db.Pickup[scope] != nil
		}
		if attempt, ok := db.Attempts[scope]; ok {
			out["pairAttempt"] = attempt.view(db.Accounts[s.slot(attempt.Account)])
		}
	} else if e.l == nil {
		out["sites"] = db.siteChoices()
		if d := db.lastIdentity(); d != nil {
			row := d.summary()
			db.Launch.showAvatar(row)
			row["scope"] = db.Last.scope()
			row["origin"] = db.Last.Origin
			out["lastLogin"] = row
		}
	}
	if e.l != nil {
		out["loginSession"] = e.l.sessionID
		out["me"] = e.l.identityView()
		out["lobby"] = e.l.lobbyView()
		out["directory"] = e.l.friendsView()
	}
	if v := e.resume; v != nil {
		out["reconnecting"] = !v.expired
		out["expired"] = v.expired
	}
	if e.room.Load() == nil && e.visit != nil && e.visit.retry != nil && ticks() < e.visit.retry.until {
		out["rejoin"] = e.visit.offer()
	}
	return out
}
func (e *application) open(ctx context.Context, s site) error {
	if e.t != nil && e.t.site.same(s) && e.t.h2.CanTakeNewRequest() {
		return nil
	}
	if e.l != nil || e.sas != nil {
		return busy
	}
	e.closeTunnel()
	floor, err := e.v.snapshot().floor(s)
	if err != nil {
		return err
	}
	t, err := dial(ctx, s, floor, e.transport())
	if err != nil {
		return err
	}
	if err = e.v.remember(s, t.gen); err != nil {
		t.close()
		return err
	}
	t.log = e.log
	t.clock = e.clock
	e.t = t
	return nil
}
func (e *application) closeTunnel() {
	if e.t != nil {
		e.t.close()
		e.t = nil
	}
}
func (e *application) dropContinuity() {
	if e.resume != nil {
		clear(e.resume.previous)
		e.resume = nil
	}
}
func (e *application) abandonEnrollment() {
	if en := e.enroll; en != nil {
		en.device.wipe()
		clear(en.backup)
		e.enroll = nil
	}
}
func (e *application) forgetPlan() {
	if e.plan != nil {
		clear(e.plan.password)
		e.plan = nil
	}
}
func (e *application) disconnect(ctx context.Context, logout bool) {
	e.forgetVisit()
	e.disconnectLogin(ctx, logout)
}
func (e *application) disconnectLogin(ctx context.Context, logout bool) {
	e.cancelSAS()
	e.admin.cancel()
	e.admin = nil
	e.forgetPlan()
	e.abandonEnrollment()
	if e.room.Load() != nil {
		e.leave(ctx)
	}
	if l := e.l; l != nil {
		l.cancel(context.Canceled)
		if logout {
			_ = l.t.post(ctx, "/logout", nil, nil)
		}
		l.wg.Wait()
		clear(l.marker)
		e.l = nil
	}
	e.closeTunnel()
}
func (e *application) lock(ctx context.Context) error {
	e.dropContinuity()
	e.disconnect(ctx, true)
	return e.reloadVault()
}
func (e *application) reloadVault() error {
	e.site = nil
	e.proposal = nil
	if e.v != nil {
		e.v.wipe()
	}
	var err error
	e.v, err = loadVault(e.dir, e.protect)
	return err
}
func (e *application) erase(ctx context.Context) error {
	e.disconnect(ctx, true)
	e.dropContinuity()
	e.site = nil
	e.proposal = nil
	if e.v != nil {
		e.v.wipe()
	}
	e.v = nil
	file := filepath.Join(e.dir, vaultName)
	if err := os.Remove(file); err != nil && !os.IsNotExist(err) {
		return storeError
	}
	if err := cleanTransfers(e.cache); err != nil {
		return err
	}
	var err error
	e.v, err = loadVault(e.dir, e.protect)
	return err
}

func (e *application) selected(a arguments) (*device, error) {
	if e.site == nil || key(a.Account) == nil || key(a.Device) == nil {
		return nil, invalid
	}
	acc := e.v.snapshot().Accounts[e.site.slot(key(a.Account))]
	if acc != nil {
		for _, d := range []*device{acc.Active, acc.Pending} {
			if d != nil && hx(d.ID) == a.Device && hx(d.fingerprint()) == a.Fingerprint && hx(d.Account) == a.Account && d.Request == a.Request {
				return d, nil
			}
		}
	}
	return nil, changed
}
func (e *application) stage(ctx context.Context, approved identityReplacement) (obj, error) {
	if e.enroll == nil || e.site == nil || !e.site.same(e.enroll.site) {
		return nil, invalid
	}
	d := e.enroll.device
	if err := e.v.stage(*e.site, d, approved); err != nil {
		return nil, err
	}
	saved := e.v.snapshot().Accounts[e.site.slot(d.Account)].Pending
	e.abandonEnrollment()
	// Persist before attempting the request. A lost response leaves the
	// exact same certificate, request ID and name available for inspection.
	if err := e.open(ctx, *e.site); err != nil {
		return nil, err
	}
	return e.submitApplication(ctx, saved)
}

func (e *application) submitApplication(ctx context.Context, d *device) (obj, error) {
	r, err := e.t.receipt(ctx, d, true)
	if err == nil {
		return requestView(r), nil
	}
	// A timeout, a missing receipt and a rejected application are distinct.
	// Only the form validator can authorize editing an unsent registration.
	if d.Kind == "register" && status(err, http.StatusBadRequest) &&
		(errors.Is(err, invalid) || errors.Is(err, failure("RESERVED_NICKNAME"))) {
		if saveErr := e.v.update(func(db *database) error {
			v := db.slot(*e.site, d.Account).Pending
			if v == nil || v.Request != d.Request || v.Name != d.Name {
				return changed
			}
			v.Correctable = true
			return nil
		}); saveErr != nil {
			return nil, saveErr
		}
	}
	return nil, err
}
func (e *application) applicationStatus(ctx context.Context, op string, a arguments) (obj, error) {
	d, err := e.selected(a)
	if err != nil {
		return nil, err
	}
	if d.Request == "" {
		return nil, invalid
	}
	if err = e.open(ctx, *e.site); err != nil {
		return nil, err
	}
	r, err := e.t.receipt(ctx, d, false)
	if err == nil {
		return requestView(r), nil
	}
	// Only a confirmed missing application can be sent again. In particular,
	// a decision made while the confirmation dialog was open is final.
	if !missingApplication(err) {
		return nil, err
	}
	if op != "requestAgain" {
		return nil, failure("APPLICATION_NOT_RECEIVED")
	}
	name := strings.TrimSpace(a.Name)
	if d.Kind == "register" && name == "" {
		name = d.Name
	}
	if d.Kind == "register" && !validName(name) || d.Kind == "recover" && name != "" {
		return nil, invalid
	}
	if d.Correctable != (name != d.Name) {
		return nil, invalid
	}
	if d.Correctable {
		err = e.v.update(func(db *database) error {
			v := db.slot(*e.site, d.Account).Pending
			if v == nil || v.Request != a.Request {
				return changed
			}
			v.Correctable = false
			v.Name = name
			return nil
		})
		if err != nil {
			return nil, err
		}
		d = e.v.snapshot().Accounts[e.site.slot(d.Account)].Pending
	}
	return e.submitApplication(ctx, d)
}
func missingApplication(err error) bool {
	return status(err, http.StatusNotFound) && errors.Is(err, failure("NOT_FOUND"))
}

func (e *application) forgetPending(ctx context.Context, a arguments) error {
	d, err := e.selected(a)
	if err != nil {
		return err
	}
	// Recheck after confirmation: an administrator may have approved the
	// request while the dialog was open. Only the original device can activate it.
	if d.Kind == "register" {
		if err = e.open(ctx, *e.site); err != nil {
			return err
		}
		r, lookup := e.t.receipt(ctx, d, false)
		if lookup != nil && !missingApplication(lookup) {
			return lookup
		}
		if lookup == nil && r.State != "rejected" {
			// A pending request stays on the site. Only discard it locally
			// after the user has explicitly accepted losing first activation.
			if r.State != "pending" || a.Action != "discard-pending-registration" {
				return failure("ACTIVATION_REQUIRED")
			}
		}
	}
	return e.v.update(func(db *database) error {
		slot := db.slot(*e.site, d.Account)
		if slot.Pending == nil || !bytes.Equal(slot.Pending.ID, d.ID) || slot.Pending.Request != a.Request || hx(slot.Pending.fingerprint()) != a.Fingerprint {
			return changed
		}
		slot.Pending.wipe()
		slot.Pending = nil
		return nil
	})
}
func (e *application) login(ctx context.Context, d *device, condition loginCondition) error {
	if err := e.clock.require(); err != nil {
		return err
	}
	if e.l != nil || e.sas != nil || e.site == nil || e.enroll != nil {
		return busy
	}
	if err := e.open(ctx, *e.site); err != nil {
		return err
	}
	l, err := e.t.signIn(ctx, e.v, d, condition)
	if err != nil {
		e.closeTunnel()
		return err
	}
	l.automatic = condition.idle || len(condition.previous) > 0
	e.l = l
	e.dropContinuity()
	l.watch(func(kind string, value any) {
		if l.ctx.Err() != nil {
			return
		}
		if kind == "lobby" {
			value = l.lobbyView()
		}
		e.notify(kind, value)
	})
	return nil
}
func (e *application) loginEnded() {
	l := e.l
	cause := context.Cause(l.ctx)
	// Only reconnect when the previous authenticated login can be proven.
	// A room visit may follow this exact continuity check. It carries no
	// admission, approval, keys, grants, media or drafts.
	if transient(cause) && len(l.marker) == 32 {
		e.resume = &continuity{account: hx(l.own.Account), device: hx(l.own.ID), previous: bytes.Clone(l.marker), next: ticks() + 1000}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	if e.room.Load() != nil {
		e.roomEnded(ctx)
	}
	if e.resume == nil || !roomNetworkError(cause) {
		e.forgetVisit()
	}
	e.disconnectLogin(ctx, false)
	e.showSavedAfterDenial(cause, l.own)
	v := e.state()
	v["reason"] = errorCode(cause)
	e.notify("session", v)
}

// A device switch can end the live session or reject its subsequent reconnect.
// Offer Continue only for the same saved identity, never a pending replacement.
func (e *application) showSavedAfterDenial(err error, d *device) {
	if e.resume != nil || !errors.Is(err, denied) {
		return
	}
	db := e.v.snapshot()
	if db.lastIdentity() != nil && db.Launch.matches(e.site.slot(d.Account), hx(d.ID)) {
		e.site = nil
	}
}

// One optional check halfway through a backoff interval, only after a
// prompt TCP dial failure. Keep the original due time if the route is still
// down. A late wake, a slow connection or a server-side attempt consumes
// the regular slot instead. Never start concurrent login attempts.
func (v *continuity) retry(start, now int64, err error) bool {
	quick := errors.Is(err, failedDial{}) && now >= start && now-start <= 500
	regular := v.regular
	v.regular = 0
	if quick && regular-now >= 500 {
		v.next = regular
		return true
	}
	if v.attempts >= 6 {
		return false
	}
	v.attempts++
	delay := min(15000, int64(1000)<<v.attempts)
	v.next = now + delay
	if quick {
		v.regular, v.next = v.next, now+delay/2
	}
	return true
}

func (e *application) reconnect(ctx context.Context, idle bool) error {
	v := e.resume
	if v == nil || v.expired != idle || e.l != nil || e.site == nil {
		return invalid
	}
	a := e.v.snapshot().Accounts[e.site.slot(key(v.account))]
	if a == nil || a.Active == nil || hx(a.Active.ID) != v.device {
		e.forgetVisit()
		e.dropContinuity()
		return changed
	}
	cond := loginCondition{previous: v.previous}
	if idle {
		cond = loginCondition{idle: true}
	}
	start := ticks()
	err := e.login(ctx, a.Active, cond)
	if err == nil {
		if e.visit != nil && (idle || e.visit.retry == nil || !e.visit.matches(e.l) || ticks() >= e.visit.retry.until) {
			e.forgetVisit()
		}
		return nil
	}
	if !roomNetworkError(err) {
		e.forgetVisit()
	}
	var forgotten *forgottenLogin
	if !idle && errors.As(err, &forgotten) && len(e.v.wrapped) > 0 {
		clear(v.previous)
		v.previous = nil
		v.expired = true
	} else if !idle && transient(err) && v.retry(start, ticks(), err) {
		return err
	} else {
		e.forgetVisit()
		e.dropContinuity()
		if !idle {
			e.showSavedAfterDenial(err, a.Active)
		}
	}
	return err
}
func (e *application) review(fp string) error {
	l := e.l
	if unhex(fp, 48) == nil {
		return invalid
	}
	return e.v.update(func(db *database) error {
		a := db.slot(l.t.site, l.own.Account)
		i := slices.Index(a.Review, fp)
		if i < 0 {
			return changed
		}
		a.Review = slices.Delete(a.Review, i, i+1)
		return nil
	})
}
