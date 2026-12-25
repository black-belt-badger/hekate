----------------------------- MODULE Delivery -----------------------------
EXTENDS Naturals
CONSTANT Fault
\* One active, cooperative job. Only recognized stops reach this projection.
\* The second notice and teardown may arrive during interruptible release.
VARIABLES reply, signal, count, notices, closing, resource, joined, reported, during
vars == <<reply,signal,count,notices,closing,resource,joined,reported,during>>
Init ==
  /\ reply = "running" /\ signal = "idle" /\ count = 0
  /\ notices = 0 /\ closing = FALSE /\ resource = "held"
  /\ joined = FALSE /\ reported = FALSE /\ during = "-"
Stop(shutdown) ==
  /\ ~joined /\ ~closing /\ (shutdown \/ notices < 2)
  /\ closing' = shutdown
  /\ notices' = IF shutdown THEN notices ELSE notices+1
  /\ during' = IF resource = "unwinding" THEN
                 (IF shutdown THEN "shutdown" ELSE "repeat") ELSE IF shutdown /\ signal = "queued" THEN "queued" ELSE during
  /\ IF reply = "running" THEN
       /\ reply' = "suppressed"
       /\ signal' = IF Fault = "drop" THEN "idle" ELSE "queued"
       /\ UNCHANGED <<count,resource>>
     ELSE IF reply = "suppressed" /\ resource = "unwinding" /\
             Fault = (IF shutdown THEN "againClose" ELSE "againCancel")
       THEN /\ count' = count+1 /\ resource' = "interrupted"
            /\ UNCHANGED <<reply,signal>>
     ELSE /\ signal' = IF shutdown /\ Fault = "orphan" /\ signal = "queued"
                         THEN "idle" ELSE signal
          /\ reply' = IF Fault = "retract" /\ reply = "committed"
                        THEN "running" ELSE reply
          /\ UNCHANGED <<count,resource>>
  /\ UNCHANGED <<joined,reported>>
Deliver ==
  /\ signal = "queued" /\ ~(closing /\ Fault = "stuck")
  /\ count' = count+1 /\ signal' = "sent" /\ resource' = "unwinding"
  /\ UNCHANGED <<reply,notices,closing,joined,reported,during>>
Release ==
  /\ resource = "unwinding"
  /\ resource' \in {"released","failed"}
  /\ UNCHANGED <<reply,signal,count,notices,closing,joined,reported,during>>
Commit ==
  /\ reply = "running" /\ reply' = "committed" /\ resource' = "released"
  /\ UNCHANGED <<signal,count,notices,closing,joined,reported,during>>
Join ==
  /\ ~joined /\ (resource \in {"released","failed"} \/
                 (Fault = "early" /\ resource = "unwinding"))
  /\ joined' = TRUE /\ reported' = (resource = "failed" /\ Fault # "hide")
  /\ UNCHANGED <<reply,signal,count,notices,closing,resource,during>>
Next == Stop(FALSE) \/ Stop(TRUE) \/ Deliver \/ Release \/ Commit \/ Join
Spec == Init /\ [][Next]_vars
Owned == (reply = "suppressed") <=> (signal \in {"queued","sent"})
Once == count <= 1 /\ resource # "interrupted"
Forward == (signal = "queued") => ENABLED (Next /\ signal' = "sent")
CanRelease == (resource = "unwinding") =>
   \A r \in {"released","failed"} : ENABLED (Next /\ resource' = r)
CanStop == (~joined /\ ~closing) =>
   /\ ENABLED (Next /\ closing')
   /\ (notices < 2 => ENABLED (Next /\ notices' = notices+1))
CanJoin == (~joined /\ resource \in {"released","failed"}) => ENABLED (Next /\ joined')
Settled == joined => resource \in {"released","failed"}
Reported == joined => (reported = (resource = "failed"))
Stable == [][reply # "running" => UNCHANGED reply]_vars
NoRepeat == ~(joined /\ during = "repeat" /\ resource = "released")
NoShutdown == ~(joined /\ during = "shutdown" /\ resource = "released")
NoTransfer == ~(joined /\ closing /\ notices = 1 /\ during = "queued" /\ count = 1 /\ resource = "released")
NoError == ~(joined /\ reported /\ during = "repeat")
NoCommit == ~(joined /\ notices = 2 /\ closing /\ reply = "committed")
=============================================================================
