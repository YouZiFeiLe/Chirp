------------------------------ MODULE Targets ------------------------------
EXTENDS Roster, TLC, Json
VARIABLES before, after, live, changed, kind, revision
Data == JsonDeserialize("target-traces.json")
Values(xs) == {xs[i] : i \in DOMAIN xs}
Rosters == Values(Data.rosters)
Init ==
    /\ before \in Rosters \cup {<<>>}
    /\ after \in Rosters
    /\ live \in (IF before = <<>> THEN {FALSE} ELSE BOOLEAN)
    /\ changed \in {0} \cup ((Values(before) \cap Values(after)) \ {1})
    /\ kind \in Values(Data.kinds)
    /\ revision \in Values(Data.revisions)
Next == UNCHANGED <<before, after, live, changed, kind, revision>>

\* Independent table from the protocol. The wrong rotation base and a
\* changed fingerprint on any continuing peer have no accepted entries.
Safe ==
    LET prior == {<<e, FALSE>> : e \in Values(before)}
        target == {<<e, e = changed>> : e \in Values(after)}
        allowed == changed = 0 /\ \E row \in Values(Data.accepted) :
                    /\ row[1] = before /\ row[2] = live /\ row[3] = after
                    /\ row[4] = kind /\ revision \in Values(row[5])
    IN ValidTarget(kind, prior, Data.oldRevision, live, target, revision) <=> allowed
=============================================================================
