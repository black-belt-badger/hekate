----------------------------- MODULE Response -----------------------------
EXTENDS Naturals, Sequences
CONSTANT Fault
\* One issued parent, at most two identified November reverse admissions.
\* A callback can outlive the read. The parent must join it before settlement.
\* actual is the adapter's completion trace. journal is the retained observation.
VARIABLES date, phase, input, active, attempts, actual, journal, busy, result, released
vars == <<date,phase,input,active,attempts,actual,journal,busy,result,released>>
Outcomes == {"ok","lost","invalid","expired","release","noHead"}
Init == /\ date \in {"nov","jul"} /\ phase = "issued" /\ input = "-"
        /\ active = 0 /\ attempts = 0 /\ actual = <<>> /\ journal = <<>>
        /\ busy = FALSE /\ result = "-" /\ released = 0
Open(h) ==
  /\ phase = "issued" /\ input' = h
  /\ phase' = IF h = "head" THEN "reading" ELSE "done"
  /\ result' = IF h = "head" THEN "-" ELSE
        IF Fault = "lazy" /\ h = "deferred" THEN "unreadable" ELSE "transport"
  /\ UNCHANGED <<date,active,attempts,actual,journal,busy,released>>
Failed == Len(actual) > 0 /\ actual[Len(actual)] # "ok"
Admit ==
  /\ phase = "reading" /\ date = "nov" /\ attempts < 2
  /\ ~(Fault = "noSecond" /\ attempts = 1)
  /\ (active = 0 \/ Fault = "overlap") /\ ~busy /\ (~Failed \/ Fault = "again")
  /\ attempts' = attempts + 1 /\ active' = attempts'
  /\ UNCHANGED <<date,phase,input,actual,journal,busy,result,released>>
Overlap ==
  /\ phase = "reading" /\ active # 0 /\ ~busy /\ busy' = TRUE
  /\ UNCHANGED <<date,phase,input,active,attempts,actual,journal,result,released>>
Finish(x) ==
  /\ active # 0 /\ active' = 0 /\ actual' = Append(actual,x)
  /\ journal' = Append(journal,[id |-> IF Fault = "cross" /\ active = 2 THEN 1 ELSE active,
        answer |-> x, retired |-> x # "noHead"])
  /\ UNCHANGED <<date,phase,input,attempts,busy,result,released>>
Close ==
  /\ phase = "reading" /\ phase' = "joining"
  /\ released' = IF Fault = "early" /\ attempts = 1 THEN 1 ELSE released
  /\ UNCHANGED <<date,input,active,attempts,actual,journal,busy,result>>
Settle ==
  /\ phase = "joining" /\ (active = 0 \/ Fault = "escape")
  /\ phase' = "done" /\ released' = 1
  /\ result' = IF Failed /\ Fault # "forget" THEN actual[Len(actual)]
               ELSE IF busy /\ Fault # "ignoreBusy" THEN "busy" ELSE "ok"
  /\ UNCHANGED <<date,input,active,attempts,actual,journal,busy>>
\* Explicitly exercise saved responders after read exit and after settlement.
Late ==
  /\ date = "nov" /\ input = "head" /\ phase \in {"joining","done"}
  /\ IF Fault = "late" /\ phase = "joining" /\ attempts = 0 THEN
       /\ attempts' = 1 /\ active' = 1 /\ UNCHANGED busy
     ELSE /\ UNCHANGED <<active,attempts>>
          /\ busy' = CASE Fault = "retouch" /\ phase = "done" /\ Failed -> ~busy
                          [] Fault = "lateMark" /\ phase = "joining" /\ active # 0 -> TRUE
                          [] OTHER -> busy
  /\ UNCHANGED <<date,phase,input,actual,journal,result,released>>
Next == (\E h \in {"head","eager","deferred"} : Open(h)) \/ Admit \/ Overlap
        \/ (\E x \in Outcomes : Finish(x)) \/ Close \/ Settle \/ Late
Spec == Init /\ [][Next]_vars

Usable == input \in {"eager","deferred"} =>
  phase = "done" /\ result = "transport" /\ released = 0 /\ attempts = 0
\* A final count alone cannot show when the parent released.
BeforeSettlement == phase # "done" => released = 0
Joined == phase = "done" => active = 0 /\ released = (IF input = "head" THEN 1 ELSE 0)
OneAtATime == /\ attempts = Len(actual) + (IF active = 0 THEN 0 ELSE 1)
              /\ attempts <= 2 /\ (date = "jul" => attempts = 0)
              /\ (active # 0 => active = attempts)
Attributed == /\ Len(actual) = Len(journal)
              /\ \A i \in 1..Len(actual) :
                    journal[i] = [id |-> i, answer |-> actual[i], retired |-> actual[i] # "noHead"]
StopOnError == \A i \in 1..Len(actual) : actual[i] # "ok" => attempts = i
Verdict == phase = "done" /\ input = "head" =>
    IF \E i \in 1..Len(actual) : actual[i] # "ok"
    THEN \A i \in 1..Len(actual) : actual[i] # "ok" => result = actual[i]
    ELSE result = (IF busy THEN "busy" ELSE "ok")
Available ==
  /\ (phase = "issued" => \A h \in {"eager","deferred","head"} : ENABLED (Next /\ input' = h))
  /\ (phase = "reading" => ENABLED (Next /\ phase' = "joining"))
  /\ (phase = "reading" /\ active # 0 /\ ~busy => ENABLED (Next /\ busy' /\ UNCHANGED attempts))
  /\ (active # 0 => \A x \in {"ok","lost","invalid","expired","release","noHead"} :
             ENABLED (Next /\ actual' = Append(actual,x) /\ active' = 0))
  /\ (phase = "reading" /\ date = "nov" /\ active = 0 /\ ~busy /\ attempts < 2 /\
          (\A i \in 1..Len(actual) : actual[i] = "ok") =>
          ENABLED (Next /\ attempts' = attempts+1 /\ active' = attempts+1))
  /\ (phase = "joining" /\ active = 0 => ENABLED (Next /\ phase' = "done"))
Closed == [][(phase \in {"joining","done"} => UNCHANGED attempts)]_vars
\* Finish can still publish an admitted child's own result. Admission
\* and the sticky overlap flag are fixed when the read closes.
JoinFrozen == [][(phase = "joining" \/ phase' = "joining") =>
                  UNCHANGED <<attempts,busy>>]_vars
Stable == [][(phase = "done" => UNCHANGED vars)]_vars
NoTwo == ~(phase = "done" /\ actual = <<"ok","ok">> /\ result = "ok")
NoBusy == ~(phase = "done" /\ busy /\ result = "busy")
NoExpiry == ~(phase = "done" /\ busy /\ result = "expired")
NoJoin == ~(phase = "joining" /\ active = 2)
NoMissing == ~(phase = "done" /\ input = "deferred" /\ date = "jul")
RetainOverlap == [][busy => busy']_vars
==============================================================================
