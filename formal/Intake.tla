----------------------------- MODULE Intake -----------------------------
EXTENDS Naturals
CONSTANT Fault
\* One candidate stdio call. Reception, worker validation, effects and
\* response commit are distinct events. Allow one November replacement.
VARIABLES date, phase, generation, seen, received, checked, job, notice, effect, checkedAt, otherBefore
pair == <<date,phase,generation>>
call == <<seen,received,checked,job,notice,effect,checkedAt,otherBefore>>
vars == <<pair,call>>
Init ==
  /\ date \in {"nov","jul"}
  /\ phase = IF date = "nov" THEN "starting" ELSE "direct"
  /\ generation = 1 /\ seen = "-" /\ received = 0 /\ checked = 0
  /\ job = "absent" /\ notice = "-" /\ effect = FALSE /\ checkedAt = "-" /\ otherBefore = FALSE
Ready ==
  /\ phase = "starting" /\ phase' = "active"
  /\ UNCHANGED <<date,generation,call>>
Expire ==
  /\ date = "nov" /\ generation = 1 /\ phase = "active"
  /\ phase' = "cold" /\ generation' = 2
  /\ UNCHANGED <<date,call>>
Reopen ==
  /\ phase = "cold" /\ phase' = "starting"
  /\ UNCHANGED <<date,generation,call>>
Receive ==
  /\ job = "absent" /\ seen' = phase /\ received' = generation
  /\ job' = IF phase \in {"active","direct"} \/ Fault = "late"
            THEN "pending" ELSE "rejected"
  /\ UNCHANGED <<pair,checked,notice,effect,checkedAt,otherBefore>>
Validate ==
  /\ job = "pending"
  /\ checked' = generation /\ checkedAt' = phase
  /\ job' = IF phase \in {"active","direct"} /\
               (received = generation \/ Fault = "rebind")
            THEN "running" ELSE "rejected"
  /\ UNCHANGED <<pair,seen,received,notice,effect,otherBefore>>
\* Each cancellation targets this call except "other". Valid notification
\* metadata can contain arbitrary progressToken values. Only July assigns
\* a type to the optional subscription ID.
Kinds == {"plain","opaqueToken","badSubscription","badMeta","badReason","other"}
Recognize(k) ==
  /\ k \notin {"badMeta","badReason","other"}
  /\ ~(Fault = "token" /\ k = "opaqueToken")
  /\ (k # "badSubscription" \/ date = "nov" \/ Fault = "subscription")
Cancel(k) ==
  /\ ~(Fault = "omit" /\ k = "opaqueToken")
  /\ job \in {"pending","running","committed"} /\ notice = "-"
  /\ notice' = k
  /\ otherBefore' = (k = "other" /\ job # "committed")
  /\ job' = IF Recognize(k) /\ (job # "committed" \/ Fault = "undo")
            THEN "suppressed" ELSE job
  /\ UNCHANGED <<pair,seen,received,checked,effect,checkedAt>>
Apply ==
  /\ job = "running" /\ ~effect /\ effect' = TRUE
  /\ UNCHANGED <<pair,seen,received,checked,job,notice,checkedAt,otherBefore>>
Commit ==
  /\ job = "running" /\ effect
  /\ ~(Fault = "strand" /\ notice = "other")
  /\ ~(Fault = "noJuly" /\ date = "jul")
  /\ job' = "committed"
  /\ UNCHANGED <<pair,seen,received,checked,notice,effect,checkedAt,otherBefore>>
Next == Ready \/ Expire \/ Reopen \/ Receive \/ Validate \/ Apply \/ Commit
        \/ (\E k \in Kinds : Cancel(k))
Spec == Init /\ [][Next]_vars
\* An observed starting or cold frame may never reach the handler, even
\* if the reader handles a subsequent successful readiness first.
Ordered == effect => (date = "jul" \/ seen = "active")
SamePair == job \in {"running","committed"} => checked = received
CurrentWork == (job = "pending" /\ received = generation /\
                 phase \in {"direct","active"}) =>
                ENABLED (Next /\ job' = "running")
Eligible == date = "jul" \/ phase = "active"
AcceptLive == (job = "absent" /\ Eligible) => ENABLED (Next /\ job' = "pending")
NoticeEnabled == (job \in {"pending","running","committed"} /\ notice = "-") =>
  \A k \in {"plain","opaqueToken","badSubscription","badMeta","badReason","other"} :
      ENABLED (Next /\ notice' = k)
StopSet == IF date = "nov" THEN {"plain","opaqueToken","badSubscription"}
           ELSE {"plain","opaqueToken"}
Cancellation == [][(notice = "-" /\ notice' # "-" /\ job # "committed") =>
    job' = (IF notice' \in StopSet THEN "suppressed" ELSE job)]_vars
Final == [][(job \in {"committed","suppressed","rejected"}) =>
              UNCHANGED <<job,effect>>]_vars
\* Check the availability of both worker steps in the full relation.
CanFinish == (job = "running") =>
  IF effect THEN ENABLED (Next /\ job' = "committed")
  ELSE ENABLED (Next /\ effect' /\ job' = "running")
StaleDenied == (job = "pending" /\ received # generation) =>
  ENABLED (Next /\ job' = "rejected")
ColdDenied == (job = "absent" /\ phase \in {"cold","starting"}) =>
  ENABLED (Next /\ job' = "rejected")
FreshOnly == [][(job # "running" /\ job' = "running") =>
   (job = "pending" /\ received = generation /\ phase \in {"active","direct"})]_vars
EffectRequiresWorker == [][(~effect /\ effect') =>
   (job = "running" /\ job' = "running" /\ checked = received)]_vars
CommitRequiresWork == [][(job # "committed" /\ job' = "committed") =>
   (job = "running" /\ effect /\ effect')]_vars
NoEarlyRefusal == ~(seen = "starting" /\ checked = 0 /\ phase = "active" /\ generation = 1 /\ job = "rejected")
NoReplacement == ~(seen = "active" /\ received = 1 /\ checked = 2 /\ checkedAt = "active" /\ job = "rejected")
NoLateCancel == ~(date = "jul" /\ notice = "opaqueToken" /\ effect /\ job = "suppressed")
NoSuccess == ~(date = "nov" /\ job = "committed" /\ notice = "other" /\ otherBefore)
NoJulyCommit == ~(date = "jul" /\ job = "committed" /\ otherBefore)
=============================================================================
