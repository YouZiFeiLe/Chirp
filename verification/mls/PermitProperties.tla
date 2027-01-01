------------------------- MODULE PermitProperties -------------------------
EXTENDS Permit

\* Independent constraints on both successful and rejected operations.
LiveAt(s, t) == s.active # 0 /\ t < s.auth /\ t < s.hard
                /\ (s.grant = 0 \/ t < s.grant)
Earliest(bounds) == CHOOSE d \in bounds : \A x \in bounds : d <= x

WellFormed(s) ==
    /\ s.latest \in 0..2 /\ s.active \in {0, s.latest}
    /\ s.issued \in 0..3 /\ s.used \subseteq 1..s.issued
    /\ s.ticket \in {0, s.issued} /\ s.ticket \notin s.used
    /\ s.since \in 0..s.now /\ s.anchor \in -1..s.now
    /\ (s.ticket = 0 => s.since = 0)
    /\ (s.ticket # 0 => s.tx /\ s.active # 0)
    /\ (s.active = 0 => ~s.tx /\ s.hard = 0 /\ s.grant = 0 /\ s.grace = 0)
    /\ s.grant \in 0..s.auth /\ s.grant <= s.hard /\ s.hard <= Hard
    /\ s.grace \in 0..s.auth /\ s.grace <= Hard
    /\ (s.grace > 0 => s.active = 2)
    /\ (s.auth = 0 => s.active = 0 /\ s.anchor = -1 /\ s.held <= 0)
    /\ s.held \in -1..2 /\ (s.held <= 0 <=> s.bound = 0)
    /\ LET c == Check(s)
           source == IF s.held = s.active THEN s.grant ELSE s.grace
           allowed == s.held > 0 /\ LiveAt(s, s.now) /\ s.now < source /\ s.now < s.bound
       IN  /\ (c.code = 0 <=> allowed)
           /\ IF allowed THEN
                 /\ c.source[1] = s.held
                 /\ c.source[2] > 0
                 /\ s.now + c.source[2] = Earliest({s.bound, source, s.auth, s.hard}
                                              \cup (IF s.grant = 0 THEN {} ELSE {s.grant}))
              ELSE c.source = <<0, 0>>

PermitLaw(s, m, reply) ==
    LET p == reply.post
        done == Field(m, "done", s.now)
        same == s.ticket = m.ticket /\ s.ticket # 0
        end == Earliest({s.since + m.ttl, s.auth, s.hard})
        accepted == same /\ m.round = s.active /\ m.ttl \in 1..3000
                    /\ Field(m, "refresh", 1000) = 1000
                    /\ LiveAt(s, s.now) /\ s.now < s.since + m.ttl
        valid == accepted /\ LiveAt(s, done) /\ done < s.since + m.ttl
    IN  /\ done >= s.now
        /\ p.now = IF accepted THEN done ELSE s.now
        /\ (reply.code = 0 <=> valid)
        /\ p.auth = s.auth
        /\ (same => p.ticket = 0)
        /\ (~same /\ LiveAt(s, s.now) => p.ticket = s.ticket /\ p.since = s.since)
        /\ IF reply.code = 0
           THEN /\ m.ticket \notin s.used /\ p.used = s.used \cup {m.ticket}
                /\ p.now = done /\ p.active = s.active /\ p.grant = end
           ELSE /\ p.used = s.used
                /\ IF LiveAt(s, p.now) THEN p.grant = s.grant /\ p.active = s.active
                   ELSE p.active = 0

Transition(s, m, reply) ==
    LET p == reply.post
    IN  /\ p.now >= s.now
        /\ (s.auth = 0 => p = s)
        /\ (m.op # "begin" => p.issued = s.issued)
        /\ (m.op # "finish" => p.used = s.used)
        /\ (m.op # "capture" => p.bound <= s.bound)
        /\ (m.op # "activate" => p.grace <= s.grace)
        /\ CASE m.op = "finish" -> PermitLaw(s, m, reply)
             [] m.op = "begin" ->
                /\ (reply.code = 0 <=> LiveAt(s, s.now) /\ m.round = s.active /\ s.tx)
                /\ (reply.code = 0 => p.ticket = s.issued + 1 /\ p.since = s.now
                                      /\ p.active = s.active /\ p.grant = s.grant)
             [] m.op = "decode" ->
                /\ reply.code = -1 /\ p.active = s.active /\ p.grant = s.grant
                /\ IF s.ticket = m.ticket THEN p.ticket = 0
                   ELSE p.ticket = s.ticket /\ p.since = s.since
             [] m.op = "activate" /\ reply.code = 0 ->
                /\ p.active = s.latest + 1 /\ p.grant = 0 /\ p.ticket = 0
                /\ p.held <= 0
                /\ p.grace = IF LiveAt(s, s.now)
                             THEN Earliest({s.now + 1000, s.grant, s.hard, s.auth}) ELSE 0
             [] m.op = "authFinish" ->
                /\ (reply.code = 0 <=> s.anchor >= 0 /\ s.now < s.auth /\ s.now < s.anchor + m.ms)
                /\ p.anchor = -1 /\ p.grant <= s.grant
                /\ (reply.code = 0 => p.auth = s.anchor + m.ms /\ p.ticket = s.ticket
                                      /\ p.grant = Earliest({s.grant, p.auth})
                                      /\ p.grace = Earliest({s.grace, p.auth}))
                /\ (s.anchor >= 0 /\ reply.code # 0 => p.auth = 0)
             [] m.op = "suspend" /\ reply.code = 0 ->
                /\ ~p.tx /\ p.ticket = 0 /\ p.grace = 0 /\ p.held <= 0
                /\ p.grant = IF Field(m, "keep", FALSE) THEN s.grant ELSE 0
             [] m.op = "capture" /\ reply.code = 0 ->
                /\ p.held = m.round /\ LiveAt(s, s.now)
                /\ p.bound > s.now /\ p.bound <= s.auth
                /\ p.bound = Earliest({IF m.round = s.active THEN s.grant ELSE s.grace,
                                       s.auth, s.hard} \cup (IF s.grant = 0 THEN {} ELSE {s.grant}))
             [] m.op = "revoke" -> p.auth = 0 /\ reply.code = 0
             [] m.op \in {"backwards", "unavailable", "rng"} ->
                p.auth = 0 /\ reply.code = (IF s.auth = 0 THEN -1 ELSE -2)
             [] OTHER -> TRUE
=============================================================================
