--------------------------- MODULE PermitReplay ---------------------------
EXTENDS PermitProperties, Json, Sequences
VARIABLES scenario, step, book

Corpus == JsonDeserialize("permit-traces.json")
ASSUME Corpus.auth = InitialAuth /\ Corpus.hard = Hard
Rows == Corpus.cases[scenario].steps
Init == /\ scenario \in DOMAIN Corpus.cases
        /\ step = 0 /\ book = Initial

Next ==
    IF step = Len(Rows)
    THEN UNCHANGED <<scenario, step, book>>
    ELSE LET m == Rows[step + 1]
             s == Clock(book, m.at)
             r == Run(s, m)
             p == r.post
             actual == <<r.code, p.active, p.ticket, p.grant, p.grace, p.auth>>
         IN  /\ Assert(m.at >= book.now, "clock moved backwards")
             /\ Assert(Transition(s, m, r), "transition contract")
             /\ Assert(actual = m.expect, <<"unexpected observation", m, actual>>)
             /\ Assert(r.source = Field(m, "source", <<0, 0>>), "unexpected receipt")
             /\ Assert(p.now = Field(m, "done", m.at), "unexpected final sample")
             /\ book' = p /\ step' = step + 1 /\ UNCHANGED scenario

Safe == WellFormed(book)
=============================================================================
