----------------------------- MODULE HandoffMC -----------------------------
EXTENDS Handoff
CONSTANTS Modes, Pair, Times, Budget
VARIABLES s, remaining
Init ==
    /\ \E mode \in Modes : s = Start(mode, Pair)
    /\ remaining = Budget
    /\ TLCSet(0, {})
Safe == SafeState(s) /\ remaining \in 0..Budget /\ s.b.now \in Times
Hit(label) ==
    IF label \in TLCGet(0) THEN TRUE
    ELSE TLCSet(0, TLCGet(0) \cup {label}) /\ PrintT(<<"A2", label>>)
InFlight(c) == c.pc \in {"ffi", "host"}

Callback(i) ==
    LET post == Step(s, i)
        c == s.calls[i]
        t == post.calls[i]
    IN  /\ CASE s.b.waiting /\ c.pc = "commit" /\ t.spent = 0 -> Hit("writerBefore")
             [] s.b.waiting /\ c.pc = "post" /\ t.spent = 1 -> Hit("writerAfter")
             [] t.status = 0 /\ t.source < s.b.active /\ s.b.grant = 0 -> Hit("gap")
             [] t.status = 0 /\ t.source = s.b.active ->
                 /\ Hit("active")
                 /\ (t.source = 2 /\ s.b.grace > s.b.now => Hit("newSource"))
             [] c.pc = "process" /\ c.newcomer /\ s.b.grace > s.b.now /\ t.code = 2 ->
                    Hit("newPeer")
             [] c.pc = "process" /\ c.dir = "tx" /\ c.packet # s.b.active
                /\ s.b.grant > s.b.now /\ t.code = 2 -> Hit("staleCapture")
             [] c.dir = "tx" /\ t.valid = 1 -> Hit("transmit")
             [] c.pc = "host" /\ t.valid = 1 /\ t.status = 2 -> Hit("fraction")
             [] c.pc = "host" /\ c.until > c.ceiling /\ s.b.grant > c.until
                /\ s.b.now = c.ceiling /\ ~c.invalid /\ t.valid = 0 ->
                    Hit("cutThenRenew")
             [] c.pc = "host" /\ c.prev /\ c.until = 250 * Ms /\ c.ceiling = c.until
                /\ s.b.grant > s.b.grace /\ s.b.now = c.ceiling
                /\ s.b.now < s.b.grace /\ ~c.invalid /\ t.valid = 0 -> Hit("issueExpiry")
             [] c.pc = "host" /\ ~c.prev /\ c.invalid /\ t.valid = 0 /\
                s.b.active = 3 /\ c.packet = 1 -> Hit("twoSwitches")
             [] c.pc = "host" /\ c.invalid /\ t.valid = 0 -> Hit("hostDrop")
             [] c.pc = "ffi" /\ t.code = 2 /\ t.spent = 1 -> Hit("ffiDrop")
             [] c.pc = "commit" /\ t.code = 2 /\ t.spent = 0 -> Hit("preDrop")
             [] c.pc = "post" /\ t.code = 2 /\ t.spent = 1 -> Hit("postDrop")
             [] OTHER -> TRUE
        /\ s' = post /\ UNCHANGED remaining

Apply(op, d) ==
    LET post == Control(s, op, d)
    IN  /\ Assert(op = "switch" \/ post.b.grace <= s.b.grace, "grace extended")
        /\ Assert(op = "switch" => post.b.grant = 0 /\ post.b.grace <= s.b.grant
                   /\ post.b.grace <= s.b.now + Second /\ post.b.grace <= s.b.auth
                   /\ post.b.grace <= s.b.hard, "invalid switch")
        /\ CASE op = "announce" /\ Pair /\ Reading(s.calls[1]) /\ Reading(s.calls[2]) ->
                    Hit("drainBoth")
             [] op = "renew" /\ Pair /\ s.b.now = 100 * Ms /\ s.b.grant = 250 * Ms
                /\ s.calls[1].prev /\ post.b.grant > s.b.grace
                /\ (\A i \in DOMAIN s.calls : s.calls[i].pc = "ffi" /\ ~s.calls[i].invalid
                      /\ s.calls[i].ceiling = 250 * Ms) -> Hit("pairRenewal")
             [] op = "revoke" /\ (\A i \in DOMAIN s.calls : InFlight(s.calls[i])) ->
                    Hit("revocation")
             [] op = "rebind" /\ (\E i \in DOMAIN s.calls :
                        InFlight(s.calls[i]) /\ s.calls[i].dir = d) -> Hit("rebind")
             [] op = "unbind" /\ Pair /\ Reading(s.calls[1]) /\ Reading(s.calls[2]) ->
                    Hit("overlap")
             [] OTHER -> TRUE
        /\ s' = post /\ remaining' = IF s.b.waiting THEN remaining ELSE remaining - 1

Interrupt ==
    /\ ~s.b.waiting /\ remaining > 0 /\ Live(s.b)
    /\ \/ \E d \in s.b.bound : Apply("unbind", d)
       \/ ~Drained(s) /\ Apply("announce", "rx")
       \/ /\ Drained(s)
          /\ \/ \E i \in DOMAIN s.calls : Apply("rebind", s.calls[i].dir)
             \/ \E op \in {"revoke", "mute", "restore", "suspend", "stop", "auth"} :
                   Apply(op, "rx")
             \/ s.b.sender /\ \E op \in {"renew","shorten"} : Apply(op,"rx")
             \/ s.b.active < 3 /\ Apply("switch", "rx")

Next ==
    LET running == {i \in DOMAIN s.calls : s.calls[i].pc # "done"}
    IN IF s.b.waiting /\ Drained(s)
       THEN \/ \E op \in {"mute", "restore", "revoke"} : Apply(op, "rx")
            \/ Live(s.b) /\ s.b.active < 3 /\ Apply("switch", "rx")
            \/ Live(s.b) /\ \E op \in {"suspend", "stop", "auth"} : Apply(op, "rx")
       ELSE IF running = {} THEN UNCHANGED <<s, remaining>>
       ELSE \/ \E i \in running : Callback(i)
            \/ Interrupt
            \/ \E t \in {t \in Times : t > s.b.now} :
                 /\ s' = At(s, t) /\ UNCHANGED remaining
                 /\ (s.b.now = 250 * Ms /\ t = Second /\ s.b.grace = t /\
                     (\E i \in running : InFlight(s.calls[i]) /\ s.calls[i].prev
                         /\ ~s.calls[i].invalid /\ s.calls[i].ceiling = t) => Hit("graceJump"))
=============================================================================
