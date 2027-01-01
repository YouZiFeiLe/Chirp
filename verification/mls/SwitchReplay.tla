---------------------------- MODULE SwitchReplay ----------------------------
EXTENDS Switch, Json
VARIABLES index, pos, s
Data == JsonDeserialize("switch-traces.json")
Scenario == Data.cases[index]
Rows == Scenario.steps
Init ==
    /\ index \in DOMAIN Data.cases
    /\ pos = 0
    /\ s = Initial(Scenario.kind, Scenario.n, Scenario.grant)
Next ==
    IF pos = Len(Rows) THEN UNCHANGED <<index, pos, s>>
    ELSE LET m == Rows[pos + 1]
             u == At(s, m[1])
             r == Run(u, m[2])
             p == r.post
             actual == <<m[1], m[2], r.code, p.active, p.grant, p.grace,
                        IF CanSend(p) THEN 1 ELSE 0, p.proof, p.ticket>>
         IN /\ Assert(m[1] >= s.now, "nonmonotone clock")
            /\ Assert(Transition(u, m[2], r), <<"switch", Scenario.name, m, r>>)
            /\ Assert(actual = m, <<"switch replay", Scenario.name, m, actual>>)
            /\ s' = p /\ pos' = pos + 1 /\ UNCHANGED index
Safe == StateLaw(s)
=============================================================================
