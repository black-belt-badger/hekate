----------------------------- MODULE Reviewed -----------------------------
EXTENDS Interaction
\* Specialize the low-level machine to a supervised, reviewed operation.
\* The catalogue can change before either scan. A server may also change
\* AFTER the last observation. No client-side lock freezes a remote peer.
VARIABLES remote, bound, seen, outcome, settled, bad
extra == <<remote,bound,seen,outcome,settled,bad>>
VARIABLE receipt
allvars == <<vars,extra,receipt>>
InitR == /\ Init /\ receipt = "unread" /\ remote \in {"A","B","invalid"}
         /\ bound = "-" /\ seen = "-" /\ outcome = "unissued"
         /\ settled = "open" /\ bad = {}
Change == /\ (Fault # "freezeIssued" \/ phase # "Issued")
          /\ remote' \in {"A","B","invalid"} \ {remote}
          /\ UNCHANGED <<vars,bound,seen,outcome,settled,bad>>
Inspect ==
  /\ bound = "-" /\ ~sealed /\ phase = "Review" /\ current
  /\ remote # "invalid" \/ Fault = "schema"
  /\ bound' = remote
  /\ UNCHANGED <<vars,remote,seen,outcome,settled,bad>>
GrantR(w) == /\ Grant(w) /\ (bound # "-" \/ Fault = "blind")
             /\ UNCHANGED extra
Sample ==
  /\ phase = "Resolving" /\ seen = "-" /\ seen' = IF Fault = "cached" /\ round > 0 /\ retry > 0
                                     THEN bound ELSE remote
  /\ UNCHANGED <<vars,remote,bound,outcome,settled,bad>>
Reserve ==
  /\ Issue /\ seen # "-" /\ (seen = bound \/ Fault = "drift")
  /\ bad' = IF seen # bound THEN bad \cup {"drift"} ELSE bad
  /\ outcome' = "unknown"
  /\ UNCHANGED <<remote,bound,seen,settled>>
\* A final request can commit and lose its response, or be lost before
\* commit. The same evidence is available at the time of both failures.
Lose ==
  /\ phase = "Issued" /\ Stop /\ outcome' \in {"lostBefore","lostAfter"}
  /\ UNCHANGED <<remote,bound,seen,settled,bad>>
Answer ==
  /\ Publish /\ outcome' = "accepted"
  /\ UNCHANGED <<remote,bound,seen,settled,bad>>
Again ==
  /\ Ask /\ outcome' = "intermediate"
  /\ UNCHANGED <<remote,bound,seen,settled,bad>>
ResetScan ==
  /\ \/ /\ Preflight /\ seen' = IF Fault = "keepRetry" THEN seen ELSE "-"
     \/ /\ Promote   /\ seen' = IF Fault = "keepHandoff" THEN seen ELSE "-"
  /\ UNCHANGED <<remote,bound,outcome,settled,bad>>
\* Scope exit and worker join are independent. Cancel can occur between them.
Return ==
  /\ settled = "open" /\ owner = "gone" /\ (Idle \/ Fault = "early")
  /\ settled' = CASE outcome = "accepted" -> "confirmed"
                   [] outcome \in {"lostBefore","lostAfter"} ->
                        IF Fault = "assume" THEN "confirmed"
                        ELSE IF Fault = "guess" /\ outcome = "lostAfter" THEN "verified"
                        ELSE IF Fault = "silent" /\ round > 0 THEN "stopped"
                        ELSE "uncertain"
                   [] OTHER -> "stopped"
  /\ UNCHANGED <<vars,remote,bound,seen,outcome,bad>>
\* A lookup can establish only identity, conflict with approval, or match it.
Check ==
  /\ settled = "uncertain"
  /\ receipt' \in (IF outcome = "lostAfter" THEN {"identity","conflict","matched"} ELSE {"absent"})
  /\ settled' = IF Fault = "wrongReceipt" /\ receipt' = "absent" THEN "verified"
                ELSE IF Fault = "missingFirst" /\ round = 0 /\ receipt' = "absent" THEN "stopped"
                ELSE IF receipt' = "matched" \/ (Fault = "weak" /\ receipt' = "identity")
                     THEN "verified" ELSE "unresolved"
  /\ UNCHANGED <<vars,remote,bound,seen,outcome,bad>>
Core == ResetScan \/ Sample \/ Reserve \/ Lose \/ Answer \/ Again \/ Return
            \/ ((Seal \/ InterruptExit \/ Exit \/ Release \/ ReleaseClaim
                \/ InterruptReturn \/ Join \/ (Stop /\ phase # "Issued"))
                /\ UNCHANGED extra)
AdvanceR == Core /\ UNCHANGED receipt
Other == Change \/ Inspect
         \/ (\E w \in Workers : GrantR(w) \/ ((Start(w) \/ Discard(w)) /\ UNCHANGED extra))
         \/ ((Rotate \/ Leave \/ Refuse) /\ UNCHANGED extra)
NextR == AdvanceR \/ Check \/ (Other /\ UNCHANGED receipt)
SpecR == InitR /\ [][NextR]_allvars /\ WF_allvars(AdvanceR)
Known == (bound = "-") => ((\A w \in Workers : jobs[w] = "empty") /\ issued = {})
Compatible == bound # "invalid"
BoundAtIssue == "drift" \notin bad
\* A matching value alone cannot show that this attempt sampled it.
\* Start preserves seen. Only Sample can populate it during resolution.
Cleared == phase = "Review" => seen = "-"
BindingStays == [][(bound # "-") => (bound' = bound)]_allvars
LostStays == settled \in {"uncertain","verified","unresolved"} =>
               outcome \in {"lostBefore","lostAfter"}
ReturnedAnswer == (settled # "open" /\ outcome = "accepted") => settled = "confirmed"
JoinedOnReturn == settled # "open" => (Idle /\ ~claimed /\ sealed /\ Terminal)
NoGuess == settled = "confirmed" => outcome = "accepted"
Verified == settled = "verified" => outcome = "lostAfter"
OutcomeStable == outcome = "accepted" => result = "Answer"
FinishR == (owner = "gone" ~> settled # "open")
NoVerified == settled # "verified"
NoMissing == settled # "unresolved"
NoChangedSample == ~(seen # "-" /\ seen # bound /\ phase = "Stopped" /\ issued = {})
\* Changed declarations can be sampled after either kind of return.
NoRetryChange == ~(phase = "Resolving" /\ retry > 0 /\ seen # "-" /\ seen # bound)
NoHandoffChange == ~(phase = "Resolving" /\ round > 0 /\ retry = 0 /\ seen # "-" /\ seen # bound)
\* A later change remains possible after the last sample.
ChangeDuringIssue ==
  /\ phase = "Issued" /\ remote' # remote
  /\ UNCHANGED <<vars,bound,seen,outcome,settled,bad,receipt>>
CanChangeIssued == phase = "Issued" => ENABLED (NextR /\ ChangeDuringIssue)
\* A trace must actually cross the change edge after a matching reservation.
NoLateChange == [][~(remote = bound /\ seen = bound /\ ChangeDuringIssue)]_allvars
NoFollow == ~(round > 0 /\ retry > 0 /\ settled = "confirmed")

NewSample == [][(seen = "-" /\ seen' # "-") =>
    (phase = "Resolving" /\ phase' = "Resolving" /\ seen' = remote /\ remote' = remote)]_allvars
ReturnKnowledge == [][(settled = "open" /\ settled' # "open" /\ outcome \in {"lostBefore","lostAfter"})
                      => settled' = "uncertain"]_allvars
LookupBeforeVerification == [][(settled # "verified" /\ settled' = "verified") =>
    (settled = "uncertain" /\ receipt = "unread" /\ receipt' = "matched" /\ outcome = "lostAfter")]_allvars
ReceiptResult == /\ (receipt = "matched" => settled = "verified")
                 /\ (receipt \in {"conflict","identity"} => settled = "unresolved")
MissingIsUnresolved == receipt = "absent" => settled = "unresolved"
NoMissingFirst == ~(round = 0 /\ receipt = "absent" /\ settled = "unresolved")
NoRestoredChange == ~(phase = "Resolving" /\ round > 0 /\ retry > 0 /\ seen # "-" /\ seen # bound)
NoLostBeforeFollow == ~(round > 0 /\ settled = "unresolved" /\ receipt = "absent")
NoLostAfterFollow == ~(round > 0 /\ settled = "verified" /\ receipt = "matched")
NoConflict == receipt # "conflict"
NoIdentity == receipt # "identity"
SelectedAtInspect == [][(bound = "-" /\ bound' # "-") =>
    (bound' = remote /\ remote' = remote)]_allvars
==============================================================================
