------------------------------ MODULE Delivery -----------------------------
EXTENDS Integers, Sequences, FiniteSets, TLC, Json

\* V2, one invocation under the book read guard. 1 = active, 2 = previous.
\* The authentication mask and each clock interruption are independent inputs.
VARIABLES row, shape, s
Corpus == JsonDeserialize("delivery-traces.json")
Rows == Corpus.cases
Prefix(r) == <<r[1], r[2], r[3]>>
Stops == {"pass", "before", "after", "ffi"}
Controls ==
    {<<"tx", 0, cut>> : cut \in Stops}
    \cup {<<"rx", m, cut>> : m \in {0, 3}, cut \in {"pass", "between"}}
    \cup {<<"rx", m, cut>> : m \in {1, 2},
                   cut \in (Stops \cup {"between", "sample", "deadline", "late"})}
    \cup {<<"rx", 2, cut>> : cut \in {"activeLive", "activeEnd"}}
ASSUME /\ {Prefix(Rows[i]) : i \in DOMAIN Rows} = Controls
       /\ Len(Rows) = Cardinality(Controls)
       /\ DOMAIN Corpus.shapes = {"next", "jump", "late", "cleanup"}
Tx == row[1] = "tx"
Mask == row[2]
Cut == row[3]
Want == row[4]
Shapes == IF Tx THEN {"next"} ELSE IF Cut = "late" THEN {"late"}
          ELSE {"next", "jump", "late", "cleanup"}
Rounds == IF Tx THEN {1} ELSE {1, 2}
Items(xs) == {xs[i] : i \in DOMAIN xs}
Layout == Corpus.shapes[shape]
Target == Layout[1]
Start == [next |-> Layout[2], late |-> Items(Layout[3])]
Result == [next |-> Layout[4], late |-> Items(Layout[5])]
Consume(w) ==
    IF Target < w.next THEN [w EXCEPT !.late = @ \ {Target}]
    ELSE [next |-> Target + 1, late |-> w.late \cup (w.next .. (Target - 1))]
Available(w) == Target >= w.next \/ Target \in w.late
\* Milliseconds. A short ordinary grant on the active round can expire
\* before the previous source, even if the previous leaf is still fresh.
EntryTime == IF shape = "cleanup" THEN 500 ELSE 0
ActiveEnd == IF Cut \in {"activeLive", "activeEnd"} THEN EntryTime + 250 ELSE 3000
SourceEnd(r) == IF r = 1 THEN ActiveEnd ELSE 1000
SampleTime ==
    CASE Cut = "deadline" -> SourceEnd(Mask)
      [] Cut = "late" -> 500
      [] Cut = "activeLive" -> ActiveEnd - 1
      [] Cut = "activeEnd" -> ActiveEnd
      [] OTHER -> EntryTime
PassedExpiry == Cut \in {"late", "deadline"} /\ shape = "late"
PendingCleanup ==
    IF shape # "cleanup" THEN {}
    ELSE IF s.pc = "active" THEN Rounds
    ELSE IF s.pc = "previous" \/ Cut = "between" THEN {2}
    ELSE {}
\* "live" concerns the tested leaf only. "expired" represents unrelated old
\* entries eligible for cleanup even when a subsequent trial is rejected.
Init ==
    /\ row \in {Rows[i] : i \in DOMAIN Rows}
    /\ shape \in Shapes
    /\ s = [pc |-> IF Tx THEN "before" ELSE "active",
            winner |-> IF Tx THEN 1 ELSE 0, trees |-> [r \in Rounds |-> Start],
            expired |-> IF shape = "cleanup" THEN Rounds ELSE {},
            spent |-> {}, private |-> 0, output |-> 0, code |-> -1, charge |-> 0]
    /\ TLCSet(0, {})

Finish(t, code, output) ==
    [t EXCEPT !.pc = "done", !.code = code, !.output = output, !.private = 0]
Fail(t, code) == Finish(t, code, 0)
Commit(t) == [t EXCEPT !.pc = "post", !.trees[t.winner] = Consume(@),
                       !.spent = @ \cup {t.winner}, !.private = t.winner]
Expire(t) == [t EXCEPT !.trees = [r \in Rounds |-> [t.trees[r] EXCEPT !.late = {}]]]
Try(t, r, success, next) ==
    LET u == [t EXCEPT !.expired = @ \ {r}, !.pc = next]
    IN IF ~success THEN u
       ELSE IF u.winner # 0 THEN Fail(u, 3)
       ELSE [u EXCEPT !.winner = r, !.private = r]

Advance ==
    CASE s.pc = "active" -> Try(s, 1, Mask \in {1, 3}, "previous")
      [] s.pc = "previous" -> IF Cut = "between" THEN Fail(s, 2)
                              ELSE Try(s, 2, Mask \in {2, 3}, "select")
      [] s.pc = "select" -> IF s.winner = 0 THEN Fail([s EXCEPT !.charge = 1], 3)
                            ELSE [s EXCEPT !.pc = "before"]
      [] s.pc = "before" -> IF Cut = "before" THEN Fail(s, 2)
                            ELSE IF Tx THEN Commit(s) ELSE [s EXCEPT !.pc = "sample"]
      [] s.pc = "sample" ->
           IF SampleTime >= SourceEnd(s.winner) \/ (shape = "late" /\ SampleTime >= 500)
           THEN Fail(Expire(s), 1)
           ELSE IF Cut = "sample" \/ SampleTime >= ActiveEnd THEN Fail(s, 2)
           ELSE Commit(s)
      [] s.pc = "post" -> IF Cut = "after" THEN Fail(s, 2) ELSE [s EXCEPT !.pc = "ffi"]
      [] s.pc = "ffi" -> IF Cut = "ffi" THEN Fail(s, 2) ELSE Finish(s, 0, s.private)
      [] s.pc = "done" -> s

\* The oracle below never consults the running winner or private scratch.
Selected == IF Tx THEN {1} ELSE IF Mask \in {1, 2} THEN {Mask} ELSE {}
Authorized == IF Cut \in {"pass", "activeLive", "after", "ffi"} THEN Selected ELSE {}
Number(set) == IF set = {} THEN 0 ELSE CHOOSE r \in set : TRUE
Safe ==
    /\ s.spent \subseteq Authorized
    /\ \A r \in Rounds :
          LET w == IF r \in s.spent THEN Result ELSE Start
              stale == PassedExpiry /\ s.pc = "done"
          IN /\ s.trees[r] = (IF stale THEN [w EXCEPT !.late = {}] ELSE w)
             /\ Available(s.trees[r]) = (r \notin s.spent /\ ~stale)
    /\ s.expired = PendingCleanup
    /\ (s.pc \in {"post", "ffi"} => s.spent = {s.private})
    /\ (s.pc # "done" => s.output = 0 /\ s.code = -1)
    /\ (s.pc = "done" =>
         /\ s.spent = Authorized /\ s.private = 0
         /\ s.output = (IF Cut \in {"pass", "activeLive"} THEN Number(Selected) ELSE 0)
         /\ (s.output # 0) = (s.code = 0)
         /\ s.charge = (IF ~Tx /\ Mask = 0 /\ Cut = "pass" THEN 1 ELSE 0)
         /\ <<s.code, Number(s.spent), s.output, s.charge>> = Want)

Hit(label) ==
    IF label \in TLCGet(0) THEN TRUE
    ELSE TLCSet(0, TLCGet(0) \cup {label}) /\ PrintT(<<"V2", label>>)
Witness(t) ==
    IF t.pc # "done" THEN TRUE ELSE
    CASE Tx /\ t.spent # {} /\ t.code = 2 -> Hit("txDrop")
      [] ~Tx /\ t.output = 1 -> Hit("active")
      [] t.output = 2 -> IF Cut = "activeLive" THEN Hit("shortActiveLive") ELSE Hit("previous")
      [] Cut = "activeEnd" /\ t.code = 2 -> Hit("shortActiveEnd")
      [] Mask = 3 /\ t.code = 3 -> Hit("ambiguous")
      [] t.charge = 1 /\ shape = "cleanup" -> Hit("failedCleanup")
      [] Cut = "sample" /\ t.code = 2 -> Hit("lastSample")
      [] Cut = "late" /\ t.code = 1 -> Hit("lateExpiry")
      [] ~Tx /\ Cut = "after" /\ t.spent # {} -> Hit("postDrop")
      [] ~Tx /\ Cut = "ffi" /\ t.spent # {} -> Hit("ffiDrop")
      [] OTHER -> TRUE

Next ==
    LET t == Advance
    IN  /\ Assert(s.spent \subseteq t.spent, "rollback")
        /\ Assert(t.spent = s.spent \/
               (s.pc = (IF Tx THEN "before" ELSE "sample") /\ t.spent = Selected
                /\ Available(s.trees[s.winner])), "commit outside a unique live trial")
        /\ Assert(s.pc = "done" \/ t.pc # s.pc, "stalled invocation")
        /\ Witness(t)
        /\ s' = t /\ UNCHANGED <<row, shape>>
=============================================================================
