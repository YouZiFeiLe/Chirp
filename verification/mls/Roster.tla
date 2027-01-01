------------------------------- MODULE Roster -------------------------------
EXTENDS Integers, FiniteSets
\* An element is the entire entry/identity tuple. Host checks the local
\* identity, uniqueness and positive revision before consulting this rule.
ValidTarget(kind, prior, oldRev, live, target, rev) ==
    LET n == Cardinality(target)
        same == prior = target /\ rev = oldRev
    IN IF prior = {}
       THEN \/ kind = "first" /\ n = 1 /\ rev = 2
            \/ kind = "add" /\ n >= 2 /\ rev > n
       ELSE CASE kind = "add" -> live /\ rev = oldRev + 1 /\ prior \subseteq target
                                 /\ Cardinality(target \ prior) = 1
               [] kind = "rotate" -> live /\ same
               [] kind = "rebuild" -> ~live /\ (same \/
                      (target \subseteq prior /\ target # prior /\ rev > oldRev))
               [] OTHER -> FALSE
=============================================================================
