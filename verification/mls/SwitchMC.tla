----------------------------- MODULE SwitchMC -----------------------------
EXTENDS Switch
CONSTANTS Scenarios, Times, Budget
VARIABLES s, remaining
Members == {<<"first",1,FALSE>>, <<"join",2,FALSE>>, <<"join",3,FALSE>>,
             <<"add",2,TRUE>>, <<"add",3,TRUE>>, <<"recover",1,FALSE>>,
             <<"recover",2,FALSE>>, <<"recover",3,FALSE>>,
             <<"shrink",1,FALSE>>, <<"shrink",2,FALSE>>}
Rotations == {<<"rotate", n, grant>> : n \in 1..3, grant \in BOOLEAN}

Init ==
    /\ \E spec \in Scenarios :
         LET start == Initial(spec[1], spec[2], spec[3])
         IN \/ s = start
            \/ /\ start.active = 1
               /\ s = [start EXCEPT !.baseHard = 2000, !.grant = Min(@, 2000)]
    /\ remaining = Budget
    /\ TLCSet(0, {})
Safe == StateLaw(s) /\ remaining \in 0..Budget /\ s.now \in Times
Hit(label) ==
    IF label \in TLCGet(0) THEN TRUE
    ELSE TLCSet(0, TLCGet(0) \cup {label}) /\ PrintT(<<"A1", label>>)

Witness(op, r) ==
    LET p == r.post
    IN CASE op = "activate" /\ r.code = 0 ->
               /\ Hit(s.kind)
               /\ (s.ticket >= 0 => Hit("inFlight"))
               /\ (p.grace > 0 => Hit("grace"))
               /\ (p.n > 1 /\ p.grant > 0 /\ p.proof = 0 => Hit("grantOnly"))
               /\ (p.proof > 0 => Hit("proof"))
               /\ (Rotation(s) /\ s.q < s.a /\ s.a < s.b /\ s.b < s.now
                   /\ p.grant > 0 /\ p.proof > 0 => Hit("fourSamples"))
               /\ (Rotation(s) /\ s.frozenGrant /\ ~s.sender => Hit("suspended"))
               /\ (Rotation(s) /\ ~s.frozenGrant /\ CanSend(s) => Hit("gapAtFreeze"))
               /\ (Rotation(s) /\ s.frozenGrant /\ CanSend(s) =>
                    CASE s.a + 3000 - s.now = 999 /\ p.grant = 0 -> Hit("left999")
                      [] s.a + 3000 - s.now = 1000 /\ p.grant = 0 -> Hit("left1000")
                      [] p.grant - s.now = 1001 -> Hit("left1001")
                      [] OTHER -> TRUE)
         [] op = "foreign" /\ s.b >= 0 /\ p = s -> Hit("foreign")
         [] op = "check" /\ s.phase = 2 /\ r.code # 0 /\ p.phase = 0 -> Hit("unverified")
         [] op = "candidatePermit" /\ s.ticket >= 0 /\ r.code # 0 /\ p.ticket = s.ticket ->
               Hit("isolation")
         [] op = "wrong" /\ s.b >= 0 /\ CanSend(s) /\ p.active = 0 -> Hit("lateFailure")
         [] op = "invalid" /\ s.b < 0 /\ CanSend(p) /\ p.phase = 0 -> Hit("earlyFailure")
         [] op = "revoke" /\ s.b >= 0 /\ p.closed -> Hit("revocation")
         [] op = "withdraw" /\ s.phase >= 2 /\ CanSend(p) -> Hit("pending")
         [] op = "formal" /\ s.active = 1 /\ s.phase >= 2 /\ p.active = 0 -> Hit("formal")
         [] op = "reply" /\ s.active = 2 /\ s.inFlight /\ r.code # 0 -> Hit("lateReply")
         [] op = "anchor" /\ s.b >= 0 /\ s.b < s.now /\ p.b = s.b -> Hit("anchor")
         [] op = "renew" /\ s.active = 2 /\ s.grant = 0 /\ CanSend(p) /\ p.proof = 0 ->
               Hit("ordinary")
         [] OTHER -> TRUE

Apply(op, cost) ==
    LET r == Run(s, op)
    IN /\ Assert(Transition(s, op, r), <<"switch", s, op, r>>)
       /\ Witness(op, r)
       /\ s' = r.post /\ remaining' = remaining - cost

Local ==
    /\ s.phase > 0
    /\ \/ s.phase = 1 /\ Apply("ready", 0)
       \/ Apply("verify", 0)
       \/ Apply("check", 0)
       \/ Rotation(s) /\ s.phase >= 2 /\ Apply("challenge", 0)
       \/ Rotation(s) /\ s.phase = 4 /\ Apply("freeze", 0)
       \/ \E op \in {"retry", "anchor", "activate", "wrong", "invalid",
                      "foreign", "candidatePermit", "discard"} : Apply(op, 0)
       \/ Rotation(s) /\ s.b >= 0 /\ Apply("veto", 0)

Interrupt ==
    /\ remaining > 0
    /\ \/ \E op \in {"revoke", "self", "leave", "renew", "begin", "reply", "suspend", "stop"} :
                Apply(op, 1)
       \/ s.kind = "add" /\ s.phase > 0 /\ Apply("withdraw", 1)
       \/ s.active = 1 /\ Size(s) > 1 /\ Apply("formal", 1)

Jump ==
    \E t \in {t \in Times : t > s.now} :
          LET p == At(s, t)
          IN /\ Assert(t < s.hard \/ (p.active = 0 /\ p.phase = 0), "hard expiry")
             /\ Assert(s.grant = 0 \/ t < s.grant \/ p.active = 0, "grant expiry")
             /\ Assert(s.active # 1 \/ t < s.baseHard \/ (p.active = 0 /\ p.phase = 0),
                       "base hard expiry")
             /\ Assert(s.active # 2 \/ t >= s.hard \/ (s.grant > 0 /\ t >= s.grant)
                       \/ p.active = 2, "new round inherits old hard deadline")
             /\ (s.active = 1 /\ s.sender /\ s.b >= 0 /\ t = s.baseHard /\ t < s.hard
                  /\ p.active = 0 => Hit("earlierBase"))
             /\ (s.active = 2 /\ t = s.baseHard /\ s.grant > t /\ p.active = 2
                  => Hit("pastBase"))
             /\ (Rotation(s) /\ s.active = 2 /\ s.now = 1999 /\ s.grant = 3000
                  /\ t = s.grant /\ p.active = 0 => Hit("installedExpiry"))
             /\ (t = s.hard /\ s.grant = 0 /\ s.b >= 0 => Hit("expiry"))
             /\ (s.grant > 0 /\ t = s.grant /\ s.ticket >= 0 /\ s.b >= 0 => Hit("baseExpiry"))
             /\ s' = p /\ UNCHANGED remaining

Next ==
    \/ Local
    \/ Interrupt
    \/ Jump
    \/ /\ s.phase = 0
       /\ \E op \in {"activate", "foreign", "reply", "begin", "suspend"} : Apply(op, 0)
=============================================================================
