------------------------------- MODULE Receipt -------------------------------
EXTENDS Naturals
CONSTANT Fault
\* A single issued HTTP business request, then at most one November repair.
\* Model the second 404 specifically. No concurrent body and clock faults.
VARIABLES date, status, step, delivery, issue, first, owners, repairs, releases
vars == <<date,status,step,delivery,issue,first,owners,repairs,releases>>
Modes == {"ok","raised","deferred","short","clock","interrupt","field","media"}
         \ (IF Fault = "omitMedia" THEN {"media"} ELSE {})
Init ==
  /\ date \in {"nov","jul"} /\ status \in {200,404}
  /\ step = "invoke" /\ delivery = "-" /\ issue = "-" /\ first = "-"
  /\ owners = {} /\ repairs = 0 /\ releases = 0
Expired == date = "nov" /\ status = 404
Body(m) == CASE m = "deferred" /\ Fault = "lazy" -> "clock"
             [] m \in {"raised","deferred","field"} -> "lost"
             [] m = "short" /\ Fault = "asOK" -> "ok"
             [] m = "media" -> "wrongMedia"
             [] OTHER -> m
Read(m) ==
  /\ step \in {"invoke","ready"}
  /\ delivery' = m /\ issue' = Body(m)
  /\ first' = IF step = "invoke"
                THEN (IF Fault = "firstWrong" /\ m = "field" THEN "ok" ELSE m)
                ELSE IF Fault = "rewrite" /\ m = "short"
                  THEN CASE first = "field" -> "ok" [] first = "ok" -> "field" [] OTHER -> first
                  ELSE first
  /\ owners' = IF step = "invoke" /\ Expired THEN {"invoke"}
               ELSE IF step = "ready" /\ Fault = "twice" /\ m \in {"clock","interrupt"}
                    THEN owners \cup {"ready"} ELSE owners
  /\ step' = IF step = "invoke" THEN "release" ELSE "retire"
  /\ UNCHANGED <<date,status,repairs,releases>>
Release ==
  /\ step \in {"release","retire"}
  /\ step' = IF step = "release" /\ Expired /\ issue \notin {"clock","interrupt"}
             THEN "repair" ELSE "done"
  /\ releases' = IF Fault = "batch" THEN
       (IF step' = "repair" THEN releases ELSE releases+1+repairs)
       ELSE releases+1
  /\ IF Fault = "rewriteLast" /\ step = "retire" THEN
       /\ delivery' = CASE delivery = "media" -> "ok" [] delivery = "ok" -> "media" [] OTHER -> delivery
       /\ issue' = Body(delivery')
     ELSE UNCHANGED <<delivery,issue>>
  /\ UNCHANGED <<date,status,first,owners,repairs>>
Repair ==
  /\ step = "repair" /\ step' = "ready" /\ repairs' = repairs+1
  /\ UNCHANGED <<date,status,delivery,issue,first,owners,releases>>
Next == (\E m \in Modes : Read(m)) \/ Release \/ Repair
Spec == Init /\ [][Next]_vars
Provenance == /\ (issue = "clock") = (delivery = "clock")
              /\ (issue = "interrupt") = (delivery = "interrupt")
              /\ (issue = "lost") = (delivery \in {"deferred","raised","field"})
\* Expected classification is independent of Body, including short reads.
ExactIssue == issue = CASE delivery \in {"raised","deferred","field"} -> "lost"
                        [] delivery = "media" -> "wrongMedia"
                        [] OTHER -> delivery
\* The initial entity must already be retired when repair starts.
ReleaseOrder == releases = CASE step \in {"invoke","release"} -> 0
                              [] step = "done" -> repairs + 1
                              [] OTHER -> 1
ReadyAfterRepair == step \in {"ready","retire"} => Expired /\ repairs = 1
Owner == owners = (IF Expired /\ step # "invoke" THEN {"invoke"} ELSE {})
Terminal == step = "done" =>
  /\ releases = repairs+1
  /\ repairs = (IF date = "nov" /\ status = 404 /\ first \in {"ok","raised","deferred","short","field","media"}
                THEN 1 ELSE 0)
\* The oracle has its own domain. Removing a mode from Next cannot
\* simultaneously shrink the universally quantified obligation.
RequiredModes == {"ok","raised","deferred","short","clock","interrupt","field","media"}
AllReads == step \in {"invoke","ready"} =>
  \A m \in RequiredModes :
    ENABLED (Next /\ delivery' = m /\ step' = (IF step = "invoke" THEN "release" ELSE "retire"))
\* Validate the initial record against the actual delivery. The subsequent
\* read changes delivery and issue, but must never change this history.
FirstRecord ==
  /\ (step = "invoke" <=> first = "-")
  /\ (step # "invoke" => delivery \in RequiredModes)
  /\ (step \in {"release","repair","ready"} => first = delivery)
KeepFirst == [][step # "invoke" => UNCHANGED first]_vars
\* The read fixes both fields, even if a later rewrite could still
\* satisfy ExactIssue and preserve the first record.
KeepRead == [][(step \notin {"invoke","ready"}) => UNCHANGED <<delivery,issue>>]_vars
Advances == step # "done" => ENABLED (Next /\ step' # step)
NoFieldRepair == ~(step = "done" /\ first = "field" /\ repairs = 1 /\ issue = "short")
NoRepair == ~(step = "done" /\ first = "deferred" /\ repairs = 1 /\ issue = "interrupt")
NoClock == ~(step = "done" /\ repairs = 1 /\ issue = "clock")
NoJuly == ~(step = "done" /\ date = "jul" /\ status = 404 /\ first = "deferred")
PreserveHead == [][UNCHANGED <<date, status>>]_vars
==============================================================================
