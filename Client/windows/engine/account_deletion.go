//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"context"
	"crypto/subtle"
	"errors"
	"net/http"
	"time"
)

const (
	deletionUnavailable failure = "ACCOUNT_DELETION_UNAVAILABLE"
	deletionUncertain   failure = "ACCOUNT_DELETION_UNCERTAIN"
)

func (l *login) deletionIdentity(db *database) (*device, error) {
	entry := db.Accounts[l.t.site.slot(l.own.Account)]
	if entry == nil || entry.Active == nil || !bytes.Equal(entry.Active.ID, l.own.ID) ||
		!bytes.Equal(entry.Active.bundle(), l.own.bundle()) {
		return nil, changed
	}
	return entry.Active, nil
}

func (l *login) removeDeletedAccount(db *database) error {
	if _, err := l.deletionIdentity(db); err != nil {
		return err
	}
	s := l.t.site
	slot, scope := s.slot(l.own.Account), s.scope()
	entry := db.Accounts[slot]
	entry.Active.wipe()
	entry.Pending.wipe()
	delete(db.Accounts, slot)
	delete(db.History, slot)
	if db.Launch != nil && db.Launch.Slot == slot {
		db.Launch = nil
	}
	if bytes.Equal(db.Attempts[scope].Account, l.own.Account) {
		if p := db.Pickup[scope]; p != nil {
			p.wipe()
			delete(db.Pickup, scope)
		}
		delete(db.Attempts, scope)
	}
	return nil
}

// Mutations are never retried. Even a successful HTTP response needs the
// exact deletion receipt, including EOF, before any local keys can be removed.
func (t *tunnel) submitAccountDeletion(ctx context.Context, mac []byte) error {
	ctx, cancel := context.WithTimeout(ctx, 25*time.Second)
	defer cancel()
	body, err := t.request(ctx, "/account/delete", pack(obj{"mac": mac}), "", false)
	if err != nil {
		var response *serviceError
		if status(err, http.StatusNotFound) {
			return deletionUnavailable
		}
		if errors.As(err, &response) && response.status >= 400 && response.status < 500 {
			return err
		}
		return deletionUncertain
	}
	defer body.Close()
	receipt, err := limited(body, 1)
	if err != nil || !bytes.Equal(receipt, []byte{0xf6}) {
		return deletionUncertain
	}
	return nil
}

func (e *application) deleteAccount(ctx context.Context, a arguments) (obj, error) {
	l := e.l
	if l == nil {
		return nil, noLogin
	}
	if !a.Confirmed || a.Action != "delete-my-site-account" ||
		len(e.v.wrapped) != 0 && (len(a.Secret) != 32 || subtle.ConstantTimeCompare(a.Secret, e.v.secret) != 1) {
		return nil, denied
	}
	if e.sas != nil {
		return nil, busy
	}
	// The identifiers in the desktop confirmation are guards only. The
	// server selects the owner from the authenticated tunnel on both calls.
	if a.Session == "" || a.Session != l.sessionID || e.t != l.t || e.site == nil || !e.site.same(l.t.site) ||
		a.Scope != l.t.site.scope() || a.Account != hx(l.own.Account) || a.Device != hx(l.own.ID) ||
		a.Fingerprint != hx(l.own.fingerprint()) {
		return nil, changed
	}
	if err := l.requireCurrent(); err != nil {
		return nil, err
	}
	db := e.v.snapshot()
	local, err := l.deletionIdentity(db)
	if err != nil {
		return nil, err
	}
	if err = l.t.core.verifyLocal(local); err != nil {
		return nil, err
	}
	var challenge []byte
	if err = l.t.post(ctx, "/account/delete/challenge", nil, &challenge); err != nil {
		if status(err, http.StatusNotFound) {
			return nil, deletionUnavailable
		}
		return nil, err
	}
	mac, err := l.t.deviceProof(local, challenge)
	if err != nil {
		return nil, err
	}
	defer clear(mac)
	// Persist this before writing the mutation, so even a process exit
	// cannot cause a launch to sign in again after a lost receipt.
	autologin := db.Launch.matches(l.t.site.slot(local.Account), a.Device) && db.Launch.Enabled
	if autologin {
		if err = e.v.changeLaunch(local, false); err != nil {
			return nil, err
		}
	}
	if err = l.requireCurrent(); err == nil {
		err = ctx.Err()
	}
	if err == nil {
		err = l.t.submitAccountDeletion(ctx, mac)
	}
	if err != nil && err != deletionUncertain {
		if autologin {
			if restoreErr := e.v.changeLaunch(local, true); restoreErr != nil {
				return nil, restoreErr
			}
		}
		return nil, err
	}
	// Stop background profile and trust writers before changing the vault.
	e.attemptedLaunch = true
	e.dropContinuity()
	e.disconnect(ctx, false)
	result := "uncertain"
	if err == nil {
		result = "deleted"
		if e.v.update(l.removeDeletedAccount) != nil {
			result = "localCleanupIncomplete"
		}
	}
	l.own.wipe()
	if e.reloadVault() != nil && result == "deleted" {
		result = "localCleanupIncomplete"
	}
	out := e.state()
	out["accountDeletion"] = result
	return out, nil
}
