------------------------------- MODULE Cleanup -------------------------------
EXTENDS Sequences
CONSTANT Fault
\* One acquired parent. A November reverse 404 also owns a child. At most
\* one recovery and one reuse probe follow retirement. Callbacks cooperate.
VARIABLES route, phase, raw, recorded, quarantine, traffic, stop, dispose, ticket
vars == <<route,phase,raw,recorded,quarantine,traffic,stop,dispose,ticket>>
Modes == {"ok","lazyOK","raised","deferred"}
Init ==
  /\ route \in {"nov","jul","parent404","child404"}
  /\ phase = (IF route = "child404" THEN "child" ELSE "parent")
  /\ raw = <<>> /\ recorded = <<>> /\ quarantine = FALSE /\ traffic = <<>>
  /\ stop = "-" /\ dispose = "-" /\ ticket = <<>>
\* A lazy result can escape its guard only in a faulty variant.
Guard(m,site) ==
  CASE m = "deferred" /\ Fault = site -> "escaped"
    [] m \in {"raised","deferred"} -> "failed"
    [] OTHER -> "ok"
Release(m) ==
  /\ phase \in {"child","parent"}
  /\ raw' = Append(raw,m)
  /\ LET r == Guard(m,phase) IN
       /\ recorded' = IF r = "escaped" THEN recorded ELSE Append(recorded,r)
       /\ quarantine' = (quarantine \/ (r = "failed" /\ (Fault # "forget" \/ phase # "child")))
  /\ phase' = IF phase = "child" THEN "parent" ELSE "decide"
  /\ UNCHANGED <<route,traffic,stop,dispose,ticket>>
Decide ==
  /\ phase = "decide"
  /\ traffic' = IF quarantine /\ Fault # "reuse" THEN <<>>
                ELSE IF route \in {"parent404","child404"} THEN <<"recover","probe">>
                ELSE <<"probe">>
  /\ phase' = "stop"
  /\ UNCHANGED <<route,raw,recorded,quarantine,stop,dispose,ticket>>
Stop(m) ==
  /\ phase = "stop" /\ stop' = m /\ phase' = "dispose"
  /\ UNCHANGED <<route,raw,recorded,quarantine,traffic,dispose,ticket>>
Dispose(m) ==
  /\ phase = "dispose" /\ dispose' = m /\ phase' = "publish"
  /\ UNCHANGED <<route,raw,recorded,quarantine,traffic,stop,ticket>>
Publish ==
  /\ phase = "publish" /\ phase' = "done"
  /\ LET s == Guard(stop,"stop")
         d == Guard(dispose,"dispose")
         outcome == IF s = "failed" THEN
                      IF d = "failed" /\ Fault # "both" THEN "BothFailed" ELSE "StopFailed"
                    ELSE IF d = "failed" THEN "DisposalFailed" ELSE "Clean"
     IN ticket' = IF "escaped" \in {s,d} THEN <<>> ELSE <<quarantine,outcome>>
  /\ UNCHANGED <<route,raw,recorded,quarantine,traffic,stop,dispose>>
Next == (\E m \in Modes : Release(m) \/ Stop(m) \/ Dispose(m)) \/ Decide \/ Publish
Spec == Init /\ [][Next]_vars

\* Derive expectations from raw callback results independently of Guard.
Bad(m) == m \in {"raised","deferred"}
AnyFailure == \E i \in DOMAIN raw : Bad(raw[i])
Recorded == recorded = [i \in DOMAIN raw |-> IF Bad(raw[i]) THEN "failed" ELSE "ok"]
Quarantine == quarantine = AnyFailure
NoTraffic == AnyFailure => traffic = <<>>
CanUse == ~AnyFailure /\ phase \in {"stop","dispose","publish","done"} =>
  traffic = (IF route \in {"nov","jul"} THEN <<"probe">> ELSE <<"recover","probe">>)
InOrder ==
  /\ Len(raw) = (CASE phase = "child" -> 0
                   [] phase = "parent" -> IF route = "child404" THEN 1 ELSE 0
                   [] OTHER -> IF route = "child404" THEN 2 ELSE 1)
  /\ (stop \in Modes <=> phase \in {"dispose","publish","done"})
  /\ (dispose \in Modes <=> phase \in {"publish","done"})
Delivered == (phase = "done" <=> ticket # <<>>)
Exact == ticket # <<>> =>
  ticket = <<AnyFailure, CASE Bad(stop) /\ Bad(dispose) -> "BothFailed"
                           [] Bad(stop) -> "StopFailed"
                           [] Bad(dispose) -> "DisposalFailed"
                           [] OTHER -> "Clean">>
Advances == phase # "done" => ENABLED (Next /\ phase' # phase)
AllModes ==
  \A m \in {"ok","lazyOK","raised","deferred"} :
    /\ (phase \in {"child","parent"} => ENABLED (Next /\ raw' = Append(raw,m)))
    /\ (phase = "stop" => ENABLED (Next /\ stop' = m))
    /\ (phase = "dispose" => ENABLED (Next /\ dispose' = m))
NoRepair == ~(phase = "done" /\ route = "child404" /\ traffic = <<"recover","probe">>
              /\ ticket = <<FALSE,"Clean">>)
NoCombined == ~(phase = "done" /\ route = "child404" /\ raw = <<"deferred","lazyOK">>
                /\ stop = "deferred" /\ dispose = "deferred"
                /\ ticket = <<TRUE,"BothFailed">>)
NoJuly == ~(phase = "done" /\ route = "jul" /\ raw = <<"lazyOK">>
            /\ traffic = <<"probe">> /\ ticket = <<FALSE,"Clean">>)
PublishFromHistory == [][
  /\ (phase = "publish" => ticket' = <<AnyFailure,
       IF Bad(stop) THEN (IF Bad(dispose) THEN "BothFailed" ELSE "StopFailed")
       ELSE (IF Bad(dispose) THEN "DisposalFailed" ELSE "Clean")>>)
  /\ (phase \in {"dispose","publish","done"} => UNCHANGED stop)
  /\ (phase \in {"publish","done"} => UNCHANGED dispose)
  /\ (phase = "done" => UNCHANGED ticket)
  ]_vars
==============================================================================
