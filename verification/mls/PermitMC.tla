----------------------------- MODULE PermitMC -----------------------------
EXTENDS PermitProperties
CONSTANTS Times, Durations, AuthStarts, AuthDurations, Receipts
VARIABLE book

Init == book = Initial /\ TLCSet(0, {})
Safe == WellFormed(book) /\ book.now \in Times

\* Only diagnostic, never part of the modeled state. One worker records
\* each successful witness once, including rejected self-looping replies.
Hit(label) ==
    IF label \in TLCGet(0) THEN TRUE
    ELSE TLCSet(0, TLCGet(0) \cup {label}) /\ PrintT(<<"P1", label>>)

Witness(m, r) ==
    CASE m.op = "activate" /\ r.code = 0 -> Hit("activation")
      [] m.op = "revoke" /\ book.ticket # 0 /\ book.held > 0 /\ r.post.auth = 0 ->
            Hit("revocation")
      [] m.op = "capture" /\ r.code = 0 /\ m.round # book.active /\ book.grant = 0 ->
            Hit("grace")
      [] m.op = "decode" /\ book.ticket # 0 /\ r.post.ticket = 0 -> Hit("cancellation")
      [] m.op = "begin" /\ Field(m, "state", 0) = 5 /\ book.ticket # 0
         /\ LiveAt(book, book.now) /\ r.post.ticket = 0 -> Hit("invalidReplacement")
      [] m.op = "authFinish" /\ r.code = 0 /\ r.post.grant < book.grant -> Hit("shortening")
      [] m.op = "authBegin" /\ r.code = 0 /\ book.anchor >= 0 /\ book.anchor < book.now
         /\ r.post.anchor = book.now -> Hit("replaceAnchor")
      [] m.op = "sweep" /\ book.auth > 0 /\ book.now >= book.auth /\ r.post.auth = 0 ->
            Hit("sweepAuth")
      [] m.op = "sweep" /\ book.active # 0 /\ book.now = book.grant /\ book.ticket # 0
         /\ r.post.active = 0 /\ r.post.ticket = 0 -> Hit("sweepRound")
      [] m.op = "sweep" /\ book.grace > 0 /\ book.now = book.grace
         /\ r.post.active # 0 /\ r.post.grace = 0 -> Hit("sweepGrace")
      [] m.op = "finish" /\ r.code = 0 /\ book.bound > 0 /\ r.post.bound < book.bound ->
            Hit("cutReceipt")
      [] m.op = "finish" /\ r.code = 0 /\ r.post.grant > book.grant /\ book.grant > 0 ->
            Hit("renewal")
      [] m.op = "finish" /\ book.ticket # 0 /\ m.ticket < book.ticket /\ r.post.ticket # 0 ->
            Hit("late")
      [] m.op = "finish" /\ m.ticket = book.ticket /\ book.now < book.grant
         /\ r.post.now = book.grant /\ r.post.active = 0 -> Hit("expiry")
      [] OTHER -> TRUE

\* Assertions here fail a run even when another transition has already
\* visited the same state. Never filter out a failing successor.
Step(m) ==
    LET r == Run(book, m)
    IN  /\ Assert(Transition(book, m, r), <<"transition contract", m, r>>)
        /\ Witness(m, r)
        /\ book' = r.post

\* Reports can be lost (no delivery), reordered or duplicated arbitrarily.
\* With a stale ticket, a wrong round or invalid timing fields, the first
\* check returns immediately and no final sample can be taken.
Responses ==
    \/ \E token \in 1..book.issued :
        \/ Step([op |-> "decode", ticket |-> token])
        \/ \E r \in 1..2 :
             Step([op |-> "finish", round |-> r, ticket |-> token, ttl |-> 3000])
    \/ /\ book.ticket # 0
       /\ LET t == book.ticket
              r == book.active
          IN  \/ Step([op |-> "finish", round |-> r, ticket |-> t, ttl |-> 0])
              \/ Step([op |-> "finish", round |-> r, ticket |-> t, ttl |-> 3000, refresh |-> 999])
              \/ \E ttl \in Durations, done \in {d \in Times : d >= book.now} :
                    Step([op |-> "finish", round |-> r, ticket |-> t, ttl |-> ttl, done |-> done])

Control ==
    \/ /\ book.latest < 2 /\ book.now < Hard /\ book.now < book.auth
       /\ Step([op |-> "activate", round |-> book.latest + 1])
    \/ /\ book.issued < 3
       /\ \E r \in 1..2 : Step([op |-> "begin", round |-> r])
    \/ /\ book.ticket # 0
       /\ \E r \in 1..2 : Step([op |-> "begin", round |-> r, state |-> 5])
    \/ /\ book.active # 0
       /\ \E keep \in BOOLEAN : Step([op |-> "suspend", round |-> book.active, keep |-> keep])
    \/ /\ book.now \in AuthStarts /\ Step([op |-> "authBegin"])
    \/ /\ book.anchor >= 0
       /\ \E ms \in AuthDurations : Step([op |-> "authFinish", ms |-> ms])
    \/ Step([op |-> "sweep"])
    \/ Step([op |-> "revoke"])
    \/ Step([op |-> "unavailable"])
    \/ /\ book.now > 0 /\ Step([op |-> "backwards"])
    \/ /\ book.tx /\ LiveAt(book, book.now) /\ Step([op |-> "rng"])

Receipt ==
    /\ Receipts
    /\ IF book.held = 0
       THEN \E r \in 1..2 : Step([op |-> "capture", round |-> r])
       ELSE book' = [book EXCEPT !.held = 0, !.bound = 0]

Next ==
    \/ Responses
    \/ Control
    \/ book.auth # 0 /\ Receipt
    \/ \E t \in Times : t > book.now /\ book' = Clock(book, t)
=============================================================================
