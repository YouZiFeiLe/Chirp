//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net"
	"os"
	"time"

	"github.com/gorilla/websocket"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpapi"
)

// The control loop owns one visit, from an explicit enter until its final
// exit. The desktop only gets an opaque, single-episode ID. Neither a login
// nor a room name on its own is authority to start another visit.
type roomVisit struct {
	scope, account, device, fingerprint string
	admin                               bool
	room, name                          string
	password                            []byte
	retry                               *roomRejoin
}

type roomRejoin struct {
	id, cause, login string
	next, until      int64
	attempts         int
	entries          map[string]bool
	finish           func(error)
}

var rejoinDelays = [...]int64{400, 1000, 2000}

func newRoomVisit(l *login, p *roomPlan) *roomVisit {
	return &roomVisit{scope: l.t.site.scope(), account: hx(l.own.Account), device: hx(l.own.ID),
		fingerprint: hx(l.own.fingerprint()), admin: l.user.Admin,
		room: p.room, name: p.name, password: bytes.Clone(p.password)}
}

func (v *roomVisit) matches(l *login) bool {
	return v.scope == l.t.site.scope() && v.account == hx(l.own.Account) && v.device == hx(l.own.ID) &&
		v.fingerprint == hx(l.own.fingerprint()) && v.admin == l.user.Admin
}

func (e *application) forgetVisit() {
	if e.visit != nil {
		clear(e.visit.password)
		e.visit = nil
	}
}

func (e *application) stopRejoin(err error) {
	if v := e.visit; v != nil && v.retry != nil {
		e.notify("rejoinStopped", obj{"id": v.retry.id, "reason": errorCode(err)})
	}
	e.forgetVisit()
}

// transient and errorCode also cover application failures, unknown EOFs,
// cancellations and HTTP errors. None of those proves network loss.
func roomNetworkError(err error) bool {
	var service *serviceError
	if err == nil || errors.Is(err, context.Canceled) || errors.As(err, &service) ||
		errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) || errors.Is(err, net.ErrClosed) {
		return false
	}
	if errors.Is(err, context.DeadlineExceeded) || errors.Is(err, os.ErrDeadlineExceeded) ||
		errors.Is(err, failedDial{}) || errors.Is(err, dialTimeout{}) ||
		websocket.IsCloseError(err, websocket.CloseAbnormalClosure) {
		return true
	}
	var op *net.OpError
	return errors.As(err, &op) && (op.Net == "tcp" || op.Net == "tcp4" || op.Net == "tcp6") &&
		(op.Op == "read" || op.Op == "write" || op.Op == "dial")
}

// The first cause must opt in. A concurrent denial can still veto recovery
// while the old workers drain. In particular a round hard stop and a 403
// suspension can both be displayed as GROUP_LEASE_EXPIRED.
func (r *admission) recoverableLoss() string {
	r.gate.Lock()
	defer r.gate.Unlock()
	if r.noReturn.Load() || r.interrupted || r.forcedMute || r.txExhausted || r.suspended ||
		r.deniedAt != 0 || r.withdrawn(r.entry) || r.l.auth.Load().remaining() == 0 ||
		!r.connected.Load() && r.readyBy == 0 {
		return ""
	}
	if lobby := r.l.lobby.Load(); lobby != nil && lobby.Maintenance.Active {
		return ""
	}
	loginErr := context.Cause(r.l.ctx)
	if loginErr != nil && !roomNetworkError(loginErr) {
		return ""
	}
	err := context.Cause(r.ctx)
	if err == nil && loginErr != nil {
		// The parent's Done may fire before it has cancelled every child.
		err = loginErr
	}
	var end *roomFailure
	if errors.As(err, &end) {
		switch end.source {
		case "expiry", "permit":
			now := ticks()
			if end.cause == failure("GROUP_LEASE_EXPIRED") && r.live != nil &&
				r.grant > 0 && r.grant <= now && now < r.live.deadline {
				return "lease"
			}
		case "events", "signal", "heartbeat":
			if roomNetworkError(end.cause) {
				return end.source
			}
		}
	} else if loginErr != nil && roomNetworkError(err) {
		return "tunnel"
	}
	return ""
}

// The desktop acknowledges actual playout readiness. A reservation, a group
// switch or a first grant alone must not reset the three-attempt budget.
func (r *admission) confirmConnected() error {
	r.gate.Lock()
	if r.interrupted || !r.allowed() || r.media == nil || !r.media.available() {
		r.gate.Unlock()
		return noPermit
	}
	r.connected.Store(true)
	done := r.rejoinDone
	r.rejoinDone = nil
	if done != nil {
		r.revision++ // publish the full grant after removing the ready deadline
	}
	r.gate.Unlock()
	if done != nil {
		r.requestView()
		done(nil)
	}
	return nil
}

func (p *roomRejoin) schedule(now int64) bool {
	if p.attempts >= len(rejoinDelays) {
		return false
	}
	p.next = now + rejoinDelays[p.attempts]
	return p.next < p.until
}

func (v *roomVisit) offer() obj {
	p := v.retry
	return obj{"id": p.id, "room": v.room, "number": p.attempts + 1, "next": p.next, "until": p.until}
}

func (e *application) roomEnded(ctx context.Context) {
	r, v := e.room.Load(), e.visit
	if r == nil {
		return
	}
	if v == nil || e.plan != nil || !v.matches(r.l) || r.room != v.room {
		e.leave(ctx)
		return
	}
	cause := r.recoverableLoss()
	if cause == "" {
		e.leave(ctx)
		return
	}
	at := r.endedAt.Load()
	if at == 0 {
		at = ticks()
	}
	if r.connected.Load() {
		v.retry = &roomRejoin{id: hx(id()[:16]), cause: cause, login: r.l.sessionID,
			until: at + 60000, entries: map[string]bool{r.entry: true}}
	}
	if v.retry == nil || !v.retry.schedule(at) || ticks() >= v.retry.until {
		e.leave(ctx)
		return
	}
	// Retire the audio path immediately. The next command cannot run until
	// leave has drained the workers and validated this exact entry's receipt.
	err := e.exitRoom(ctx, v.offer())
	s := r.view.Load()
	formal := r.connected.Load() || s != nil && find(s.Members, r.entry) != nil
	switch {
	case r.noReturn.Load():
		e.stopRejoin(denied)
	case err == nil:
		// "absent" cannot distinguish an earlier kick from a lost reply.
		if r.leaveKind != "admission" && (formal || r.leaveKind != "reservation") {
			e.stopRejoin(noRoom)
		}
	case roomNetworkError(context.Cause(r.l.ctx)) && transient(err) && !errors.As(err, new(*serviceError)):
		// The old tunnel is gone. Only its proven continuity login can
		// continue. Never send a leave for the old entry on the new login.
	default:
		e.stopRejoin(failure("ROOM_RELEASE_UNCONFIRMED"))
	}
}

func (e *application) rejoin(ctx context.Context, a arguments) (any, error) {
	v, l := e.visit, e.l
	if v == nil || v.retry == nil || a.ID != v.retry.id || a.Room != v.room ||
		a.Index != int64(v.retry.attempts+1) || e.room.Load() != nil {
		return nil, noRoom
	}
	if l == nil || l.ctx.Err() != nil {
		return nil, nil // the session event will either cancel or re-offer
	}
	if a.Session != l.sessionID {
		return nil, noLogin
	}
	p := v.retry
	now := ticks()
	if !v.matches(l) || p.attempts >= len(rejoinDelays) || now < p.next || now >= p.until ||
		e.plan != nil || e.sas != nil || l.lastExit.pending {
		e.forgetVisit()
		return nil, noRoom
	}
	p.attempts++
	until := min(p.until, now+20000)
	request, cancel := context.WithTimeout(ctx, time.Duration(until-now)*time.Millisecond)
	defer cancel()
	unlink := context.AfterFunc(l.ctx, cancel)
	defer unlink()
	p.finish = l.t.log.measureWithDetails(logOp{"room", "rejoin"}, obj{
		"cause": p.cause, "attempt": p.attempts, "loginRestored": l.sessionID != p.login,
	})
	result, err := e.reenter(request, v, until)
	finish := p.finish
	p.finish = nil
	if err == nil {
		return result, nil
	}
	finish(err)
	// A failed login is handled separately. Do not turn an HTTP denial into
	// a network error just because a second stream also went away.
	lostLogin := roomNetworkError(context.Cause(l.ctx))
	if ctx.Err() == nil && (roomNetworkError(err) || lostLogin && errors.Is(err, context.Canceled)) && p.schedule(ticks()) {
		if lostLogin {
			return nil, nil
		}
		return obj{"retry": v.offer()}, nil
	}
	e.forgetVisit()
	return nil, err
}

func (e *application) reenter(ctx context.Context, v *roomVisit, until int64) (any, error) {
	l := e.l
	if err := e.clock.require(); err != nil {
		return nil, err
	}
	if err := l.requireCurrent(); err != nil {
		return nil, err
	}
	var user me
	if err := l.t.post(ctx, "/me", nil, &user); err != nil {
		return nil, err
	}
	if hx(user.Account) != v.account || hx(user.Device) != v.device || !validName(user.Name) || user.Admin != v.admin {
		return nil, changed
	}
	if err := l.refreshTrust(ctx); err != nil {
		return nil, err
	}
	// Validate a fresh snapshot without replacing the ordered lobby stream.
	var state httpapi.LobbyState
	if err := l.t.post(ctx, "/state", nil, &state); err != nil {
		return nil, err
	}
	if err := l.validateLobby(state); err != nil {
		return nil, err
	}
	for _, room := range state.Rooms {
		if room.RoomID == v.room && room.HasPlace {
			// A reserve reply may have been lost. Do not silently reuse a
			// place whose entry ID we could not confirm.
			return nil, failure("ROOM_RELEASE_UNCONFIRMED")
		}
	}
	plan := &roomPlan{room: v.room, name: v.name, password: v.password, until: until}
	if err := plan.validateLobby(&lobbySnapshot{LobbyState: state}, true); err != nil {
		return nil, err
	}
	if err := plan.validate(l, false); err != nil {
		return nil, err
	}
	if _, err := l.preflight(ctx, plan.room, string(plan.password), false); err != nil {
		return nil, err
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if err := plan.validate(l, false); err != nil {
		return nil, err
	}
	return e.reserve(ctx, plan, v.retry)
}
