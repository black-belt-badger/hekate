--------------------------- MODULE Interaction ---------------------------
EXTENDS Naturals, FiniteSets
CONSTANTS MaxRound, MaxRetry, Slots, Fault
Workers == 1..Slots
VARIABLES phase, owner, sealed, current, round, retry, jobs, worker, claimed,
          issued, result, cleanup, events
vars == <<phase,owner,sealed,current,round,retry,jobs,worker,claimed,
          issued,result,cleanup,events>>
\* A slot is empty or contains the current ticket, a stale attempt in
\* this round, or a ticket from a past round. Only equality is needed.
Age(j) == IF j = "now" THEN "old" ELSE j
Past(j) == IF j = "empty" THEN j ELSE "past"
Idle == worker \in {"idle","joined"}
Terminal == phase \in {"Stopped","Finished"}
Init == /\ phase = "Review" /\ owner = "active" /\ sealed = FALSE /\ current = TRUE
        /\ round = 0 /\ retry = 0 /\ jobs = [w \in Workers |-> "empty"]
        /\ worker = "idle" /\ claimed = FALSE /\ issued = {}
        /\ result = "None" /\ cleanup = "Pending" /\ events = {}
Grant(w) ==
  /\ ~sealed /\ phase = "Review" /\ Idle /\ jobs[w] = "empty"
  /\ jobs' = [jobs EXCEPT ![w] = "now"]
  /\ UNCHANGED <<phase,owner,sealed,current,round,retry,worker,claimed,issued,result,cleanup,events>>
Start(w) ==
  /\ ~sealed /\ phase = "Review" /\ Idle
  /\ jobs[w] = "now" \/ (Fault = "old" /\ jobs[w] = "old")
  /\ jobs' = [jobs EXCEPT ![w] = "empty"]
  /\ events' = IF jobs[w] # "now" THEN events \cup {"stale"} ELSE events
  /\ phase' = "Resolving" /\ worker' = "running" /\ claimed' = TRUE
  /\ UNCHANGED <<owner,sealed,current,round,retry,issued,result,cleanup>>
Discard(w) ==
  /\ jobs[w] # "empty" /\ jobs' = [jobs EXCEPT ![w] = "empty"]
  /\ UNCHANGED <<phase,owner,sealed,current,round,retry,worker,claimed,issued,result,cleanup,events>>
Rotate ==
  /\ current /\ current' = FALSE
  /\ UNCHANGED <<phase,owner,sealed,round,retry,jobs,worker,claimed,issued,result,cleanup,events>>
Leave ==
  /\ owner = "active" /\ owner' = "leaving"
  /\ UNCHANGED <<phase,sealed,current,round,retry,jobs,worker,claimed,issued,result,cleanup,events>>
\* A pending interrupt can propagate only after the gate has closed.
Seal ==
  /\ owner = "leaving" /\ owner' = "sweeping" /\ sealed' = TRUE
  /\ UNCHANGED <<phase,current,round,retry,jobs,worker,claimed,issued,result,cleanup,events>>
InterruptExit ==
  /\ owner = "leaving"
  /\ owner' = IF Fault = "seal" THEN "gone" ELSE "sweeping"
  /\ sealed' = (Fault # "seal")
  /\ UNCHANGED <<phase,current,round,retry,jobs,worker,claimed,issued,result,cleanup,events>>
Exit ==
  /\ owner = "sweeping" /\ owner' = "gone"
  /\ phase' = IF phase = "Review" THEN "Stopped" ELSE phase
  /\ UNCHANGED <<sealed,current,round,retry,jobs,worker,claimed,issued,result,cleanup,events>>
Refuse ==
  /\ phase = "Review" /\ ~sealed /\ Idle /\ phase' = "Stopped"
  /\ UNCHANGED <<owner,sealed,current,round,retry,jobs,worker,claimed,issued,result,cleanup,events>>
Preflight ==
  /\ phase = "Resolving" /\ worker = "running"
  /\ phase' = IF retry < MaxRetry THEN "Restored" ELSE "Stopped"
  /\ worker' = "returning"
  /\ UNCHANGED <<owner,sealed,current,round,retry,jobs,claimed,issued,result,cleanup,events>>
Issue ==
  /\ phase = "Resolving" /\ Fault # "noIssue"
  /\ (~sealed \/ Fault = "late") /\ (current \/ Fault = "rotation")
  /\ events' = events \cup (IF sealed \/ owner = "gone" THEN {"closed"} ELSE {})
                \cup (IF current THEN {} ELSE {"changed"})
                \cup (IF round \in issued THEN {"duplicate"} ELSE {})
  /\ issued' = issued \cup {round} /\ phase' = "Issued"
  /\ UNCHANGED <<owner,sealed,current,round,retry,jobs,worker,claimed,result,cleanup>>
Stop ==
  /\ phase \in {"Resolving","Issued","Retiring"}
  /\ phase' = "Stopped" /\ worker' = "returning"
  /\ UNCHANGED <<owner,sealed,current,round,retry,jobs,claimed,issued,result,cleanup,events>>
Ask ==
  /\ phase = "Issued" /\ round < MaxRound /\ phase' = "Retiring"
  /\ UNCHANGED <<owner,sealed,current,round,retry,jobs,worker,claimed,issued,result,cleanup,events>>
Promote ==
  /\ phase = "Retiring" /\ (~sealed \/ Fault = "lateHandoff")
  /\ current \/ Fault = "rotatedHandoff"
  /\ events' = events \cup (IF sealed THEN {"lateOffer"} ELSE {})
                \cup (IF current THEN {} ELSE {"rotatedOffer"})
  /\ phase' = "Review" /\ round' = round+1 /\ retry' = 0
  /\ jobs' = IF Fault = "omitPast" THEN jobs ELSE [w \in Workers |-> Past(jobs[w])]
  /\ worker' = "returning"
  /\ UNCHANGED <<owner,sealed,current,claimed,issued,result,cleanup>>
Publish ==
  /\ phase = "Issued" /\ phase' = "Published" /\ result' = "Answer"
  /\ events' = IF sealed THEN events \cup {"drained"} ELSE events
  /\ UNCHANGED <<owner,sealed,current,round,retry,jobs,worker,claimed,issued,cleanup>>
Release ==
  /\ phase = "Published" /\ phase' = "Finished" /\ worker' = "returning"
  /\ cleanup' \in {"Released","Interrupted"}
  /\ result' = IF Fault = "drop" /\ cleanup' = "Interrupted" THEN "None" ELSE result
  /\ UNCHANGED <<owner,sealed,current,round,retry,jobs,claimed,issued,events>>
\* Resolving ended, but the worker still owns its claim. A cancellation at
\* this boundary cannot skip renewal or leave an orphaned running flag.
ReleaseClaim ==
  /\ worker = "returning" /\ worker' = "released" /\ claimed' = FALSE
  /\ phase' = IF phase = "Restored" THEN IF sealed THEN "Stopped" ELSE "Review" ELSE phase
  /\ retry' = IF phase = "Restored" THEN retry+1 ELSE retry
  /\ jobs' = IF phase = "Restored" /\ Fault # "omitAge" THEN [w \in Workers |-> Age(jobs[w])] ELSE jobs
  /\ UNCHANGED <<owner,sealed,current,round,issued,result,cleanup,events>>
InterruptReturn ==
  IF Fault = "settle" THEN
    /\ worker = "returning" /\ phase = "Restored" /\ worker' = "joined"
    /\ UNCHANGED <<phase,owner,sealed,current,round,retry,jobs,claimed,issued,result,cleanup,events>>
  ELSE ReleaseClaim
Join ==
  /\ worker = "released" /\ worker' = "joined"
  /\ UNCHANGED <<phase,owner,sealed,current,round,retry,jobs,claimed,issued,result,cleanup,events>>
Advance == Seal \/ InterruptExit \/ Exit \/ Preflight \/ Issue \/ Stop \/ Ask
           \/ Promote \/ Publish \/ Release \/ ReleaseClaim \/ InterruptReturn \/ Join
Next == (\E w \in Workers : Grant(w) \/ Start(w) \/ Discard(w)) \/
        Rotate \/ Leave \/ Refuse \/ Advance
Spec == Init /\ [][Next]_vars /\ WF_vars(Advance)
NoStale == "stale" \notin events
\* Check surviving grants before Join makes fresh grants possible.
\* NoStale alone only checks consumption of already invalidated grants.
Renewed == (phase = "Review" /\ worker = "released" /\ retry > 0) =>
             (\A w \in Workers : jobs[w] # "now")
Advanced == (phase = "Review" /\ worker \in {"returning","released"} /\ round > 0 /\ retry = 0) =>
              (\A w \in Workers : jobs[w] \in {"empty","past"})
NoLate == "closed" \notin events
Pinned == "changed" \notin events
UniqueIssue == "duplicate" \notin events /\ Cardinality(issued) <= round+1
Preserved == phase \in {"Published","Finished"} => result = "Answer"
ExitSealed == owner = "gone" => sealed
JoinedIdle == worker = "joined" => ~claimed /\ phase # "Restored"
HandoffOpen == "lateOffer" \notin events
HandoffPinned == "rotatedOffer" \notin events
Coherent == /\ (claimed <=> worker \in {"running","returning"})
            /\ (phase = "Review" => round \notin issued)
            /\ (phase \in {"Issued","Retiring","Published","Finished"} => round \in issued)
            /\ (cleanup # "Pending" => phase = "Finished")
Progress == /\ (claimed ~> ~claimed)
            /\ (sealed ~> Terminal)
            /\ (owner = "leaving" ~> owner = "gone")
            /\ (worker = "returning" ~> Idle)
\* Existence checks use deliberately false invariants in separate runs.
NoSuccess == ~(phase = "Finished" /\ round = MaxRound /\ retry > 0 /\
               cleanup = "Interrupted" /\ worker = "joined" /\ owner = "gone")
NoRecovery == ~(phase = "Review" /\ retry > 0 /\ ~sealed /\ worker = "joined")
NoDrain == ~(phase = "Finished" /\ "drained" \in events /\ worker = "joined" /\ cleanup = "Released")
=============================================================================
