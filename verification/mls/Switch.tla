------------------------------ MODULE Switch ------------------------------
EXTENDS Roster, Sequences, TLC
\* A1. One local admission, a successfully started proposal (63) and its
\* optional base. Times are whole ms relative to the first 63. Round 0 is
\* absent, 1 is the base, 2 is the proposed round. -1 is an absent sample.
Min(x, y) == IF x < y THEN x ELSE y
First(xs) == CHOOSE x \in xs : \A y \in xs : x <= y
BaseSize(kind, n) ==
    CASE kind = "add" -> n - 1 [] kind = "rotate" -> n [] OTHER -> 0
Size(s) == IF s.active = 2 THEN s.n ELSE BaseSize(s.kind, s.n)
Rotation(s) == s.kind = "rotate"
ActiveHard(s) == IF s.active = 1 THEN s.baseHard ELSE s.hard
\* The shared traces use stable entries and a fresh revision for each
\* changed membership. Targets checks rejected identities/revisions too.
MatchingTarget(s) ==
    LET old == CASE s.kind = "shrink" -> s.n + 1
                 [] s.kind = "recover" -> s.n
                 [] OTHER -> BaseSize(s.kind, s.n)
        prior == old + 1
        kind == CASE s.kind = "join" -> "add"
                  [] s.kind \in {"recover", "shrink"} -> "rebuild"
                  [] OTHER -> s.kind
        rev == CASE s.kind \in {"first", "join"} -> s.n + 1
                 [] s.kind \in {"add", "shrink"} -> prior + 1
                 [] OTHER -> prior
    IN ValidTarget(kind, 1..old, prior, s.active = 1, 1..s.n, rev)
Initial(kind, n, permit) ==
    LET base == BaseSize(kind, n) > 0
    IN [kind |-> kind, n |-> n, now |-> 0, closed |-> FALSE,
        active |-> IF base THEN 1 ELSE 0, sender |-> base, denied |-> FALSE,
        grant |-> IF base /\ permit THEN 3000 ELSE 0, grace |-> 0, ticket |-> -1,
        inFlight |-> FALSE,
        phase |-> 1, hard |-> 120000, baseHard |-> 120000, q |-> -1, a |-> -1, b |-> -1,
        frozenGrant |-> FALSE, proof |-> 0]
Forget(s) == [s EXCEPT !.phase = 0, !.q = -1, !.a = -1, !.b = -1, !.frozenGrant = FALSE]
Retire(s) == [Forget(s) EXCEPT !.active = 0, !.sender = FALSE, !.denied = FALSE,
                               !.grant = 0, !.grace = 0, !.ticket = -1, !.proof = 0]
At(s, t) ==
    LET u == [s EXCEPT !.now = t, !.grace = IF t >= @ THEN 0 ELSE @,
                       !.proof = IF t >= @ THEN 0 ELSE @]
    IN IF t >= s.hard \/ (s.active = 1 /\ t >= s.baseHard) \/ (s.grant # 0 /\ t >= s.grant)
       THEN Retire(u) ELSE u
Reply(s, code) == [post |-> s, code |-> code]
Ok(s) == Reply(s, 0)
Reject(s) == Reply(s, -1)
\* Room::preparing arms cleanup only after matching the candidate ID.
Fail(s) == Reject(IF s.b < 0 THEN Forget(s) ELSE Retire(s))
Once(t, now) == IF t = -1 THEN now ELSE t
CanSend(s) == s.sender /\ s.grant > s.now

\* The host supplies consistent ages with zero wire delay at 68. Native
\* and host measurements varying independently are covered by Kani.
Install(s, op) ==
    IF s.b < 0 \/ op \in {"wrong", "invalid"} \/ (Rotation(s) /\ s.denied) \/ ~MatchingTarget(s)
    THEN Fail(s)
    ELSE LET until == Min(s.a + 3000, s.hard)
             install == Rotation(s) /\ op = "activate" /\ s.frozenGrant
                        /\ CanSend(s) /\ until - s.now > 1000
             grace == Min(s.grant, s.b + 1000)
             proof == Min(Min(s.q + 5000, s.b + 1000), until)
         IN Ok([Forget(s) EXCEPT !.active = 2, !.sender = TRUE, !.denied = FALSE,
                   !.ticket = -1, !.grant = IF install THEN until ELSE 0,
                   !.grace = IF Size(s) > 1 /\ grace > s.now THEN grace ELSE 0,
                   !.proof = IF install /\ s.n > 1 /\ proof > s.now THEN proof ELSE 0])

SwitchOps == {"activate", "wrong", "invalid", "veto"}
Prepare(s, id, op) ==
    CASE s.phase = 0 \/ id # 2 -> Reject(s)
      [] op = "retry" -> Ok(s)
      [] op = "ready" -> IF s.phase = 1 THEN Ok([s EXCEPT !.phase = 2]) ELSE Fail(s)
      [] op = "verify" -> IF s.phase >= 2 THEN Ok([s EXCEPT !.phase = IF @ = 2 THEN 3 ELSE @])
                          ELSE Fail(s)
      [] op = "check" -> IF s.phase >= 3 THEN Ok([s EXCEPT !.phase = 4]) ELSE Fail(s)
      [] op = "challenge" -> IF Rotation(s) /\ s.phase >= 2
                             THEN Ok([s EXCEPT !.q = Once(@, s.now)]) ELSE Fail(s)
      [] op = "freeze" ->
            IF s.phase # 4 \/ s.q < 0 \/ ~s.sender THEN Fail(s)
            ELSE IF s.a >= 0 THEN Ok(s)
            ELSE Ok([s EXCEPT !.a = s.now, !.frozenGrant = s.grant > s.now])
      [] op = "anchor" -> IF s.phase = 4 /\ (~Rotation(s) \/ s.a >= 0)
                          THEN Ok([s EXCEPT !.b = Once(@, s.now)]) ELSE Reject(s)
      [] op = "discard" -> Ok(Forget(s))
      [] op \in SwitchOps -> Install(s, op)

\* There is one asynchronous base request. The local ordered decision and
\* delivery of its reply are separate actions. P1 explores multiple tickets.
Begin(s, id) ==
    IF s.active = id /\ s.sender
    THEN Ok([s EXCEPT !.ticket = s.now, !.inFlight = TRUE])
    ELSE Reject(s)
Run(s, op) ==
    CASE s.closed -> Reject(s)
      [] op \in {"revoke", "leave", "self"} -> Ok([Retire(s) EXCEPT !.closed = TRUE])
      [] op = "formal" -> Ok(Retire(s))
      [] op = "withdraw" -> Ok(Forget(s))
      [] op = "foreign" -> Prepare(s, 3, "activate")
      [] op = "candidatePermit" -> Begin(s, 2)
      [] op = "begin" -> Begin(s, 1)
      [] op = "reply" ->
           LET done == [s EXCEPT !.ticket = -1, !.inFlight = FALSE]
           IN IF s.ticket < 0 \/ s.ticket + 3000 <= s.now THEN Reject(done)
              ELSE Ok([done EXCEPT !.grant = Min(s.ticket + 3000, ActiveHard(s))])
      [] op = "renew" -> IF s.sender
                         THEN Ok([s EXCEPT !.grant = Min(s.now + 3000, ActiveHard(s)), !.ticket = -1])
                         ELSE Reject(s)
      [] op \in {"suspend", "stop"} ->
           IF s.active # 1 THEN Reject(s)
           ELSE Ok([s EXCEPT !.sender = FALSE, !.ticket = -1, !.grace = 0,
                             !.denied = @ \/ op = "stop",
                             !.baseHard = IF op = "stop" /\ s.grant > 0 THEN s.grant ELSE @,
                             !.grant = IF op = "stop" THEN 0 ELSE @])
      [] OTHER -> Prepare(s, 2, op)

StateLaw(s) ==
    /\ s.n \in 1..3 /\ s.active \in 0..2 /\ s.phase \in 0..4
    /\ s.hard = 120000 /\ s.ticket \in -1..s.now
    /\ (s.active = 0 => ~s.sender /\ s.grant = 0 /\ s.grace = 0)
    /\ (s.active = 1 => BaseSize(s.kind, s.n) > 0 /\ s.now < s.baseHard)
    /\ (s.active = 2 => s.phase = 0)
    /\ (s.phase > 0 => MatchingTarget(s))
    /\ (s.closed => s.active = 0 /\ s.phase = 0)
    /\ (s.ticket >= 0 => s.active = 1 /\ s.sender /\ s.inFlight)
    /\ (s.grant > 0 => s.now < s.grant /\ s.grant <= ActiveHard(s))
    /\ (s.grace > 0 => s.active = 2 /\ BaseSize(s.kind, s.n) > 1
                        /\ s.now < s.grace /\ s.grace <= s.now + 1000 /\ s.grace <= s.baseHard)
    /\ (s.proof > 0 => s.active = 2 /\ s.now < s.proof /\ s.proof <= s.grant)
    /\ (s.q >= 0 => Rotation(s) /\ s.phase >= 2 /\ s.q <= s.now)
    /\ (s.a >= 0 => s.phase = 4 /\ s.q >= 0 /\ s.q <= s.a /\ s.a <= s.now)
    /\ (s.b >= 0 => s.phase = 4 /\ s.b <= s.now /\ (~Rotation(s) \/ s.a \in 0..s.b))

DecisionLaw(s, op, r) ==
    LET p == r.post
        ready == s.phase = 4 /\ s.b >= 0 /\ op \in {"activate", "veto"}
                 /\ (~Rotation(s) \/ (s.q >= 0 /\ s.a >= 0 /\ ~s.denied))
        limit == First({s.hard, s.a + 3000})
        first == Rotation(s) /\ s.frozenGrant /\ s.grant > 0 /\ s.sender
                 /\ op # "veto" /\ limit >= s.now + 1001
        old == First({s.b + 1000, s.grant, s.baseHard})
        evidence == First({s.b + 1000, s.q + 5000, limit})
    IN /\ (r.code = 0 <=> ready)
       /\ IF ready
          THEN /\ p.active = 2 /\ p.sender /\ p.ticket = -1 /\ p.phase = 0
               /\ p.grant = IF first THEN limit ELSE 0
               /\ p.grace = IF BaseSize(s.kind, s.n) >= 2 /\ s.now < old THEN old ELSE 0
               /\ p.proof = IF first /\ s.n > 1 /\ s.now < evidence THEN evidence ELSE 0
          ELSE IF s.b >= 0 THEN p.active = 0 /\ p.phase = 0 ELSE p = Forget(s)

Transition(s, op, r) ==
    LET p == r.post
    IN /\ p.now = s.now /\ p.hard = s.hard
       /\ (s.closed => p = s /\ r.code = -1)
       /\ (s.phase = 0 => p.phase = 0)
       /\ (p.phase > 0 => /\ (s.q >= 0 => p.q = s.q)
                            /\ (s.a >= 0 => p.a = s.a /\ p.frozenGrant = s.frozenGrant)
                            /\ (s.b >= 0 => p.b = s.b))
       /\ (p.active = 2 /\ s.active # 2 => op \in SwitchOps /\ r.code = 0)
       /\ (op \in {"ready", "verify", "check", "challenge", "freeze", "anchor", "discard"}
           /\ (r.code = 0 \/ s.b < 0) =>
              /\ p.active = s.active /\ p.grant = s.grant /\ p.sender = s.sender
              /\ p.ticket = s.ticket /\ p.inFlight = s.inFlight)
       /\ (op \notin SwitchOps => p.grace <= s.grace /\ p.proof <= s.proof)
       /\ CASE op \in SwitchOps -> DecisionLaw(s, op, r)
            [] op \in {"foreign", "candidatePermit"} -> p = s /\ r.code = -1
            [] op \in {"revoke", "self", "leave"} -> p.closed
            [] op = "formal" -> p.active = 0 /\ p.phase = 0
            [] op = "withdraw" -> p = Forget(s)
            [] op \in {"suspend", "stop"} ->
                IF s.active # 1 THEN r.code = -1 /\ p = s
                ELSE /\ r.code = 0 /\ ~CanSend(p) /\ ~p.sender /\ p.ticket = -1
                     /\ p.grant = IF op = "suspend" THEN s.grant ELSE 0
            [] op = "reply" -> /\ p.ticket = -1
                               /\ (r.code = 0 <=> s.ticket >= 0 /\ s.now < s.ticket + 3000)
                               /\ (s.active # 1 => p = [s EXCEPT !.inFlight = FALSE] \/ s.closed)
            [] op = "begin" -> (r.code = 0 <=> s.active = 1 /\ s.sender)
            [] op = "renew" -> (r.code = 0 <=> s.sender)
            [] op = "anchor" -> (r.code = 0 <=> s.phase = 4 /\ (~Rotation(s) \/ s.a >= 0))
            [] op = "retry" -> p = s /\ (r.code = 0 <=> s.phase > 0)
            [] op = "verify" -> (r.code = 0 <=> s.phase >= 2)
                               /\ (r.code # 0 => p.phase = 0)
            [] op = "check" -> (r.code = 0 <=> s.phase >= 3)
                              /\ (r.code # 0 => p.phase = 0)
            [] OTHER -> s.active = p.active \/ (s.b >= 0 /\ r.code # 0)
=============================================================================
