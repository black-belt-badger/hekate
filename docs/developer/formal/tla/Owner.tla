------------------------------- MODULE Owner -------------------------------
EXTENDS Delivery
\* The calling scope and its helper have separate lifetimes. Teardown can
\* start from reader failure or caller interruption. Two more interruptions
\* may reach the caller while the helper is joining cooperative work.
VARIABLES scope, reason, pending, hits, propagated, duringRelease
owner == <<scope,reason,pending,hits,propagated,duringRelease>>
whole == <<vars,owner>>
InitO == Init /\ scope = "serving" /\ reason = "-" /\ pending = "-"
         /\ duringRelease = FALSE /\ hits = 0 /\ propagated = "-"
Begin(why) ==
  /\ scope = "serving" /\ scope' = "waiting" /\ reason' = why
  /\ pending' = IF why = "caller" THEN "original" ELSE "-"
  /\ UNCHANGED <<vars,hits,propagated,duringRelease>>
Interrupt ==
  /\ scope = "waiting" /\ ~joined /\ hits < 2
  /\ duringRelease' = (duringRelease \/ resource = "unwinding")
  /\ hits' = hits + 1
  /\ pending' = IF pending = "-" \/ Fault = "overwrite" THEN (IF hits = 0 THEN "first" ELSE "second") ELSE pending
  /\ scope' = IF Fault = "escape" /\ resource = "unwinding" THEN "outside" ELSE scope
  /\ UNCHANGED <<vars,reason,propagated>>
Finish ==
  /\ scope = "waiting" /\ joined /\ Fault # "stall"
  /\ scope' = "outside"
  /\ propagated' = IF Fault = "swallow" THEN "-" ELSE pending
  /\ UNCHANGED <<vars,reason,pending,hits,duringRelease>>
Worker ==
  /\ ((Deliver /\ ~(Fault = "noSend" /\ closing))
      \/ (Release /\ ~(Fault = "stranded" /\ reason = "caller" /\ duringRelease /\ hits = 2)
                  /\ ~(Fault = "omitFailure" /\ closing /\ resource' = "failed"))
      \/ Commit \/ (Join /\ ~(Fault = "noJoin" /\ closing))
      \/ (scope = "serving" /\ Stop(FALSE)) \/ (scope = "waiting" /\ Stop(TRUE)))
  /\ UNCHANGED owner
\* The two isolated omissions target the same worker state, with different
\* entry causes. Either lost edge can leave the destination reachable.
AfterNotice == notices = 1 /\ resource = "unwinding"
NextO == (Begin("truncated") /\ ~(Fault = "noReader" /\ AfterNotice))
      \/ (Begin("caller") /\ ~(Fault = "noCaller" /\ AfterNotice))
      \/ Interrupt \/ Finish \/ Worker
SpecO == InitO /\ [][NextO]_whole
NoEscape == scope = "outside" => joined
FirstKept == pending = (IF reason = "caller" THEN "original" ELSE IF hits > 0 THEN "first" ELSE "-")
Rethrown == scope = "outside" => propagated = pending
\* Both ways to enter teardown must exist through the composed relation.
\* Neither can progress the worker or consume a later interruption.
EnterScope == scope = "serving" =>
    \A why \in {"truncated","caller"} :
      ENABLED (NextO /\ scope' = "waiting" /\ reason' = why
                     /\ pending' = (IF why = "caller" THEN "original" ELSE "-")
                     /\ UNCHANGED <<vars,hits,propagated,duringRelease>>)
CanFinish == scope = "waiting" /\ joined => ENABLED (NextO /\ scope' = "outside")
CanRetire == scope = "waiting" /\ ~joined /\ ~closing => ENABLED (NextO /\ closing')
CanInterrupt == scope = "waiting" /\ ~joined /\ hits < 2 =>
    ENABLED (NextO /\ hits' = hits+1)
\* Check the composed worker steps. An available caller interrupt cannot
\* substitute for delivery, a specific release outcome or worker join.
CanDeliverO == ~joined /\ signal = "queued" =>
    ENABLED (NextO /\ UNCHANGED owner /\ signal' = "sent" /\ resource' = "unwinding")
CanReleaseO == ~joined /\ resource = "unwinding" =>
    \A r \in {"released","failed"} :
        ENABLED (NextO /\ UNCHANGED owner /\ resource' = r /\ ~joined')
CanJoinO == ~joined /\ resource \in {"released","failed"} =>
    ENABLED (NextO /\ UNCHANGED owner /\ joined')
OwnerLive == (scope = "outside") <=> ~ENABLED NextO
NoInterruptedRelease == ~(scope = "outside" /\ duringRelease /\ hits = 1 /\ reason = "truncated"
                          /\ resource = "released" /\ count = 1 /\ closing)
NoRepeated == ~(scope = "outside" /\ hits = 2 /\ reason = "caller" /\ count = 1)
NoFailed == ~(scope = "outside" /\ hits = 2 /\ reported /\ count = 1)
NoOrdinary == ~(scope = "outside" /\ duringRelease = FALSE /\ hits = 0 /\ reason = "truncated" /\ count = 1)
=============================================================================
