--------------------------- MODULE HandoffReplay ---------------------------
EXTENDS Handoff, Json
VARIABLES row, s
Data == JsonDeserialize("handoff-traces.json")
Values(xs) == {xs[i] : i \in DOMAIN xs}
Modes == Values(Data.directions)
Events == Values(Data.invalidate)
During == Values(Data.during)
Want(mode, cut) ==
    CASE cut # "host" -> Data.drops[cut]
      [] mode = "tx" -> Data.drops.hostTx
      [] OTHER -> Data.drops.hostRx
Rows == Values(Data.cases)
        \cup {<<m, c, e, 0, 0, Want(m,c)>> : m \in Modes, c \in {"before","post"}, e \in During}
        \cup {<<m, c, e, 0, 0, Want(m,c)>> : m \in Modes, c \in {"ffi","host"}, e \in Events}
ASSUME /\ Modes = {"tx", "rx", "old", "gap"}
       /\ Events = {"unbind","rebind","mute","restore","suspend","stop","revoke","switch","auth"}
       /\ During = {"unbind","announce"}
       /\ Cardinality(Rows) = 126
Init == /\ row \in Rows /\ s = Start(row[1], FALSE)
Input ==
    LET c == s.calls[1]
        pc == CASE row[2] = "before" -> "commit"
                [] row[2] = "start" -> "process"
                [] row[2] = "afterShorten" -> "host"
                [] OTHER -> row[2]
        applied == CASE row[2] = "afterShorten" /\ c.pc = "ffi" -> Control(s, "shorten", c.dir)
                     [] c.pc = pc -> Control(At(s, row[4]), row[3], c.dir)
                     [] OTHER -> s
    IN IF c.pc = "host" THEN At(applied, row[5]) ELSE applied
Next ==
    IF s.calls[1].pc = "done" THEN UNCHANGED <<s, row>>
    ELSE /\ Assert(s.b.now <= Input.b.now /\ row[5] >= row[4], "invalid times")
         /\ s' = Step(Input, 1) /\ UNCHANGED row
Safe ==
    /\ SafeState(s)
    /\ (s.calls[1].pc = "done" =>
          Assert(Observation(s.calls[1]) = row[6], <<"handoff replay", row, s.calls[1]>>))
=============================================================================
