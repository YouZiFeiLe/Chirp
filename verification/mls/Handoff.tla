------------------------------ MODULE Handoff ------------------------------
EXTENDS Integers, Sequences, FiniteSets, TLC
\* A2. Time in microseconds. The two callback slots use distinct directions.
\* Each packet has a unique authenticating source (ambiguity is checked by V2).
Ms == 1000
Second == 1000000
Min(x, y) == IF x < y THEN x ELSE y
Earliest(xs) == CHOOSE x \in xs : \A y \in xs : x <= y
Dirs == {"tx", "rx"}
Other(d) == IF d = "tx" THEN "rx" ELSE "tx"
ActiveEnd(b) == IF b.grant = 0 THEN b.hard ELSE Min(b.grant, b.hard)
Live(b) == b.now < b.auth /\ b.now < ActiveEnd(b)
Source(b, prev) == IF prev THEN b.old ELSE b.active
Until(b, prev) == IF prev THEN b.grace ELSE b.grant
InitialBook(mode) ==
    LET second == mode \notin {"tx", "rx"}
    IN [now |-> 0, active |-> IF second THEN 2 ELSE 1,
        old |-> IF second THEN 1 ELSE 0, grace |-> IF second THEN Second ELSE 0,
        grant |-> CASE mode \in {"gap", "gapTx", "newPeer"} -> 0
                    [] mode = "short" -> 250 * Ms [] OTHER -> 3 * Second,
        hard |-> 120 * Second, auth |-> 120 * Second, sender |-> TRUE,
        mic |-> TRUE, listen |-> TRUE, bound |-> Dirs, waiting |-> FALSE,
        gen |-> [d \in Dirs |-> 1], cuts |-> <<>>]
Call(mode) ==
    [pc |-> "process", dir |-> IF mode \in {"tx","gapTx","staleTx"} THEN "tx" ELSE "rx",
     packet |-> IF mode \in {"gapTx","current"} THEN 2 ELSE 1, newcomer |-> mode = "newPeer",
     gen |-> 0, stamp |-> 0, prev |-> FALSE, until |-> 0, spent |-> 0, code |-> -1, written |-> 0,
     valid |-> -1, status |-> -1, source |-> 0, left |-> 0,
     \* Observer fields. No decision below reads either one.
     invalid |-> FALSE, ceiling |-> 0]
Start(mode, pair) ==
    LET book == InitialBook(mode)
        tx == [Call("tx") EXCEPT !.packet = book.active]
    IN [b |-> book, calls |-> IF pair THEN <<Call(mode), tx>> ELSE <<Call(mode)>>]
Reading(c) == c.pc \in {"commit","post"}
Drained(s) == \A i \in DOMAIN s.calls : ~Reading(s.calls[i])
At(s, time) == [s EXCEPT !.b.now = time]
Replace(s, i, c) == [s EXCEPT !.calls[i] = c]

\* Writers update the book outside the processing read guard. A control
\* transition can already announce changing/closed and block new checks
\* before the writer drains readers. Unbinding does not require the writer.
Switch(b) ==
    LET grace == Min(b.now + Second, Min(b.auth, Min(b.grant, b.hard)))
    IN [b EXCEPT !.old = IF b.now < grace THEN b.active ELSE 0,
                 !.grace = IF b.now < grace THEN grace ELSE 0,
                 !.active = @ + 1, !.hard = b.now + 120 * Second,
                 !.grant = 0, !.sender = TRUE]
Change(b, op, d) ==
    CASE op \in {"pass","stale"} -> b
      [] op = "announce" -> [b EXCEPT !.waiting = TRUE]
      [] op \in {"renew", "shorten"} ->
           LET end == Min(Min(b.auth, b.hard),
                          b.now + (IF op = "renew" THEN 3000 ELSE 250) * Ms)
           IN [b EXCEPT !.grant = end,
                        !.cuts = IF end < ActiveEnd(b) THEN Append(@, end) ELSE @]
      [] op = "unbind" -> [b EXCEPT !.bound = @ \ {d}]
      [] op = "rebind" -> [b EXCEPT !.bound = @ \cup {d}, !.gen[d] = @ + 1]
      [] op = "other" -> [b EXCEPT !.gen[Other(d)] = @ + 1]
      [] OTHER ->
           LET r == [b EXCEPT !.waiting = FALSE, !.gen = [x \in Dirs |-> b.gen[x] + 1],
                             !.cuts = <<>>]
           IN CASE op = "switch" -> Switch(r)
                [] op = "twice" -> Switch(Switch(r))
                [] op = "auth" -> [r EXCEPT !.auth = b.now + 2 * Second,
                         !.grant = Min(@, b.now + 2 * Second), !.grace = Min(@, b.now + 2 * Second)]
                [] op \in {"suspend", "stop"} ->
                       [r EXCEPT !.sender = FALSE, !.old = 0, !.grace = 0,
                        !.hard = IF op = "stop" THEN ActiveEnd(b) ELSE @,
                        !.grant = IF op = "stop" THEN 0 ELSE @]
                [] op = "revoke" -> [r EXCEPT !.auth = 0, !.sender = FALSE, !.bound = {},
                                              !.old = 0, !.grace = 0, !.grant = 0]
                [] op \in {"mute","restore"} ->
                       [r EXCEPT !.mic = (op = "restore"), !.listen = (op = "restore")]

Invalidates(op, d, dir) ==
    CASE op \in {"pass","stale","renew","shorten"} -> FALSE
      [] op \in {"unbind","rebind"} -> d = dir
      [] op = "other" -> d # dir
      [] OTHER -> TRUE
Control(s, op, d) ==
    LET b == Change(s.b, op, d)
        \* The observer follows every grant, independently of the cut log.
        update(c) ==
            CASE c.pc \in {"commit","post","ffi","host"} /\ Invalidates(op, d, c.dir) ->
                     [c EXCEPT !.invalid = TRUE]
              [] c.pc \in {"ffi","host"} /\ op \in {"renew","shorten"} ->
                     [c EXCEPT !.ceiling = Min(@, b.grant)]
              [] OTHER -> c
    IN [b |-> b, calls |-> [i \in DOMAIN s.calls |-> update(s.calls[i])]]

Direction(b, c, prev) ==
    IF c.dir = "tx" THEN ~prev /\ b.mic /\ b.sender
    ELSE b.listen /\ ~(prev /\ c.newcomer)
CanStart(b, c) ==
    LET prev == c.packet # b.active
    IN ~b.waiting /\ Live(b) /\ c.dir \in b.bound /\ Direction(b, c, prev)
       /\ c.packet = Source(b, prev) /\ b.now < Until(b, prev)
Limit(b, c) ==
    LET cuts == {b.cuts[j] : j \in (c.stamp + 1)..Len(b.cuts)}
    IN Earliest({c.until, b.auth, ActiveEnd(b), Until(b, c.prev)} \cup cuts)
Current(b, c) ==
    /\ ~b.waiting /\ c.dir \in b.bound /\ b.gen[c.dir] = c.gen
    /\ Direction(b, c, c.prev) /\ b.now < Limit(b, c)
Fail(c, status) == [c EXCEPT !.pc = "done", !.code = status]
BytesOut(c) == IF c.dir = "tx" THEN 33 ELSE 3
Process(b, c) ==
    IF ~CanStart(b, c) THEN Fail(c, 2)
    ELSE LET prev == c.packet # b.active
         IN [c EXCEPT !.pc = "commit", !.gen = b.gen[c.dir], !.prev = prev,
                      !.stamp = Len(b.cuts),
                      !.until = Min(b.auth, Until(b, prev)),
                      !.ceiling = Earliest({b.auth, b.hard, Until(b, prev)}
                                       \cup (IF b.grant = 0 THEN {} ELSE {b.grant}))]
Host(b, c) ==
    LET ok == Current(b, c)
        ms == IF ok THEN (Limit(b, c) - b.now) \div Ms ELSE 0
        t == [c EXCEPT !.pc = "done", !.valid = IF ok THEN 1 ELSE 0]
    IN IF c.dir = "tx" THEN t
       ELSE IF ms = 0 THEN [t EXCEPT !.status = 2]
       ELSE [t EXCEPT !.status = 0, !.source = Source(b, c.prev), !.left = ms]
Advance(b, c) ==
    CASE c.pc = "process" -> Process(b, c)
      [] c.pc = "commit" ->
          IF Current(b, c) THEN [c EXCEPT !.pc = "post", !.spent = 1]
          ELSE Fail(c, IF c.dir = "rx" /\ b.now >= c.until THEN 1 ELSE 2)
      [] c.pc = "post" ->
          IF Current(b, c) THEN [c EXCEPT !.pc = "ffi", !.until = Min(@, ActiveEnd(b))]
          ELSE Fail(c, 2)
      [] c.pc = "ffi" ->
          IF Current(b, c)
          THEN [c EXCEPT !.pc = "host", !.written = BytesOut(c), !.code = 0]
          ELSE Fail(c, 2)
      [] c.pc = "host" -> Host(b, c)

\* Independent observer uses the original packet's round, the tightest
\* ceiling and invalidations, never the receipt's generation, stamp or tag.
LiveBounds(b, c) ==
    {b.auth, b.hard, IF c.packet = b.active THEN b.grant ELSE b.grace}
    \cup (IF b.grant = 0 THEN {} ELSE {b.grant})
Bounds(b, c) == LiveBounds(b, c) \cup {c.ceiling}
Eligible(b, c) ==
    /\ c.dir \in b.bound /\ (\A t \in LiveBounds(b,c) : b.now < t)
    /\ IF c.dir = "tx" THEN c.packet = b.active /\ b.sender /\ b.mic
       ELSE b.listen /\ (c.packet = b.active \/ (~c.newcomer /\ c.packet = b.active - 1
                                                  /\ c.packet = b.old))
Allowed(b, c) == ~c.invalid /\ b.now < c.ceiling /\ Eligible(b, c)
StepLaw(b, c, t) ==
    /\ t.spent >= c.spent
    /\ (c.pc = "process" => (t.pc = "commit" <=> ~b.waiting /\ Eligible(b, c)))
    /\ (c.pc # "process" => (Current(b, c) <=> Allowed(b, c)))
    /\ (t.spent > c.spent <=> c.pc = "commit" /\ Allowed(b, c))
    /\ (c.pc = "post" => (t.pc = "ffi" <=> Allowed(b, c)))
    /\ (c.pc = "post" /\ t.pc = "ffi" => t.until = t.ceiling)
    /\ (c.pc = "ffi" => (t.written > 0 <=> Allowed(b, c)))
    /\ (c.pc = "host" =>
         /\ (t.valid = 1 <=> Allowed(b, c))
         /\ (c.dir = "rx" =>
              IF Allowed(b, c) /\ Earliest(Bounds(b,c)) >= b.now + Ms
              THEN /\ t.status = 0 /\ t.source = c.packet /\ t.left > 0
                   /\ b.now + t.left * Ms <= Earliest(Bounds(b, c))
                   /\ b.now + (t.left + 1) * Ms > Earliest(Bounds(b, c))
              ELSE t.status = 2 /\ t.source = 0 /\ t.left = 0))
Step(s, i) ==
    LET c == s.calls[i]
        t == Advance(s.b, c)
    IN IF Assert(StepLaw(s.b, c, t), <<"handoff", s.b, c, t>>) THEN Replace(s, i, t) ELSE s
SafeState(s) ==
    /\ s.b.old \in {0, s.b.active - 1} /\ s.b.active \in 1..3
    /\ (s.b.auth = 0 => s.b.bound = {} /\ s.b.grace = 0 /\ s.b.grant = 0)
    /\ \A i \in DOMAIN s.calls :
        LET c == s.calls[i]
        IN /\ c.spent \in {0, 1}
           /\ (c.written # 0 <=> c.code = 0)
           /\ (c.code = 0 => c.written = BytesOut(c) /\ c.spent = 1)
           /\ (c.status = 0 => c.source = c.packet /\ c.left \in 1..3000)
           /\ (c.status # 0 => c.source = 0 /\ c.left = 0)
           /\ (c.pc = "done" => c.code # -1)
           /\ (s.b.waiting /\ c.pc \in {"commit","post","ffi","host"} => c.invalid)
Observation(c) == <<c.code, c.spent, c.written, c.valid, c.status, c.source, c.left>>
=============================================================================
