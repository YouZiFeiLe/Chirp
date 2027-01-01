------------------------------ MODULE Permit ------------------------------
EXTENDS Integers, TLC
CONSTANTS InitialAuth, Hard

\* One endpoint, one existing receive direction. Time is in whole ms here.
\* Zero denotes an absent ID/deadline. An anchor at time zero is legitimate.
Initial == [now |-> 0, auth |-> InitialAuth, anchor |-> -1,
            latest |-> 0, active |-> 0, tx |-> FALSE, hard |-> 0,
            grant |-> 0, grace |-> 0,
            issued |-> 0, ticket |-> 0, since |-> 0, used |-> {},
            held |-> 0, bound |-> 0]

Min(a, b) == IF a < b THEN a ELSE b
Deadline(s) == IF s.grant = 0 THEN s.hard ELSE Min(s.grant, s.hard)
Clock(s, t) == [s EXCEPT !.now = t]
Reply(s, code) == [post |-> s, code |-> code, source |-> <<0, 0>>]
Forget(s) == [s EXCEPT !.ticket = 0, !.since = 0]
Cancel(s, token) == IF token = s.ticket THEN Forget(s) ELSE s

\* held = -1 represents a still outstanding receipt from a revoked generation.
Invalidate(s) == IF s.held = 0 THEN s ELSE [s EXCEPT !.held = -1, !.bound = 0]
Clear(s) == [Invalidate(Forget(s)) EXCEPT !.active = 0, !.tx = FALSE,
                                     !.hard = 0, !.grant = 0, !.grace = 0]
Shutdown(s) == [Clear(s) EXCEPT !.auth = 0, !.anchor = -1]
Expire(s) ==
    IF s.now >= s.auth \/ (s.active # 0 /\ s.now >= Deadline(s))
    THEN Clear(s)
    ELSE IF s.now >= s.grace THEN [s EXCEPT !.grace = 0] ELSE s

\* Verified ordered activations without a bundled first grant. One second
\* of grace is offered only to the immediate predecessor's existing receiver.
Activate(s, r) ==
    LET b == Invalidate(Forget(Expire(s)))
        until == Min(b.now + 1000, Min(b.auth, b.grant))
    IN  IF r # b.latest + 1 \/ r > 2 \/ s.now >= s.auth \/ s.now >= Hard
        THEN Reply(Clear(b), -1)
        ELSE Reply([b EXCEPT !.latest = r, !.active = r, !.tx = TRUE,
                             !.hard = Hard, !.grant = 0, !.grace = until], 0)

Begin(s, r, state) ==
    LET b == Expire(s)
    IN  IF b.active # r THEN Reply(b, -1)
        ELSE IF state \notin 0..4 \/ ~b.tx THEN Reply(Forget(b), -1)
        ELSE Reply([b EXCEPT !.issued = @ + 1, !.ticket = b.issued + 1,
                             !.since = b.now], 0)

\* The writer excludes other control operations while checking a response.
\* done may advance to the first failing check or the final successful sample.
\* Earlier checks that pass can be collapsed because samples are monotone.
Finish(s, r, token, ttl, refresh, done) ==
    LET b == Expire(s)
        c == Cancel(b, token)
        until == Min(b.since + ttl, Min(b.auth, b.hard))
        d == Clock(c, done)
    IN  IF b.active # r \/ b.ticket # token \/ ttl < 1 \/ ttl > 3000
           \/ refresh # 1000 \/ b.now >= until
        THEN Reply(c, -1)
        ELSE IF done >= until \/ done >= Deadline(b)
             THEN Reply(Expire(d), -1)
             ELSE Reply([d EXCEPT !.grant = until, !.used = @ \cup {token},
                                   !.bound = Min(@, until)], 0)

AuthFinish(s, ms) ==
    LET b == [Invalidate(s) EXCEPT !.anchor = -1]
        until == s.anchor + ms
    IN  IF s.anchor < 0 THEN Reply(b, -1)
        ELSE IF s.now >= until \/ s.now >= s.auth THEN Reply(Shutdown(b), -1)
             ELSE Reply([b EXCEPT !.auth = until, !.grant = Min(@, until),
                                  !.grace = Min(@, until)], 0)

Suspend(s, r, keep) ==
    LET b == Expire(s)
        c == [Invalidate(Forget(b)) EXCEPT !.tx = FALSE, !.grace = 0]
    IN  IF s.active # r THEN Reply(s, -1)
        ELSE IF b.active # r THEN Reply(b, -1)
             ELSE IF keep THEN Reply(c, 0)
                  ELSE Reply([c EXCEPT !.hard = Deadline(b), !.grant = 0], 0)

\* bound is the effective limit of the single outstanding receipt. A2
\* separately checks immutable stamps and the history of intervening cuts.
ReceiveEnd(s, r) == IF r = s.active THEN s.grant ELSE s.grace
Capture(s, r) ==
    LET until == Min(ReceiveEnd(s, r), Min(s.auth, Deadline(s)))
    IN  IF s.now >= until \/ s.now >= Deadline(s) THEN Reply(s, 2)
        ELSE Reply([s EXCEPT !.held = r, !.bound = until], 0)
Check(s) ==
    LET until == Min(Min(s.bound, s.auth), Min(Deadline(s), ReceiveEnd(s, s.held)))
    IN  IF s.held <= 0 \/ s.now >= until THEN Reply(s, 2)
        ELSE [post |-> s, code |-> 0, source |-> <<s.held, until - s.now>>]

\* The exhaustive scheduler and the JSON replay both dispatch here.
Field(m, key, default) == IF key \in DOMAIN m THEN m[key] ELSE default
Run(s, m) ==
    CASE m.op = "check"       -> Check(s)
      [] m.op = "revoke"      -> Reply(Shutdown(s), 0)
      [] OTHER -> IF s.auth = 0 THEN Reply(s, -1)
        ELSE CASE m.op = "activate"   -> Activate(s, m.round)
               [] m.op = "begin"      -> Begin(s, m.round, Field(m, "state", 0))
               [] m.op = "decode"     -> Reply(Cancel(s, m.ticket), -1)
               [] m.op = "finish"     -> Finish(s, m.round, m.ticket, m.ttl,
                                                Field(m, "refresh", 1000), Field(m, "done", s.now))
               [] m.op = "authBegin"  -> Reply([s EXCEPT !.anchor = s.now], 0)
               [] m.op = "authFinish" -> AuthFinish(s, m.ms)
               [] m.op = "suspend"    -> Suspend(s, m.round, Field(m, "keep", FALSE))
               [] m.op = "capture"    -> Capture(s, m.round)
               [] m.op = "sweep"      -> IF s.now >= s.auth THEN Reply(Shutdown(s), -1)
                                         ELSE Reply(Expire(s), 0)
               [] m.op \in {"backwards", "unavailable", "rng"} -> Reply(Shutdown(s), -2)
=============================================================================
