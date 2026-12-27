------------------------------- MODULE Shutdown -------------------------------
EXTENDS Sequences
VARIABLES release, stop, dispose, ticket, overlapped
vars == <<release, stop, dispose, ticket, overlapped>>
Outcomes == {"ok","failed"}
Init == /\ release = "active" /\ stop = "-" /\ dispose = "-"
        /\ ticket = <<>> /\ overlapped = FALSE
Finish(r) == /\ release = "active" /\ release' = r
             /\ UNCHANGED <<stop,dispose,ticket,overlapped>>
Stop(s) == /\ stop = "-" /\ stop' = s /\ overlapped' = (release = "active")
           /\ UNCHANGED <<release,dispose,ticket>>
Dispose(d) == /\ release \in Outcomes /\ stop \in Outcomes /\ dispose = "-"
              /\ dispose' = d /\ UNCHANGED <<release,stop,ticket,overlapped>>
Publish == /\ dispose \in Outcomes /\ ticket = <<>>
           /\ ticket' = <<release,stop,dispose>>
           /\ UNCHANGED <<release,stop,dispose,overlapped>>
Next == Publish \/ \E x \in Outcomes : Finish(x) \/ Stop(x) \/ Dispose(x)
Spec == Init /\ [][Next]_vars
Order == dispose \in Outcomes => (release \in Outcomes /\ stop \in Outcomes)
Record == ticket # <<>> => (dispose \in Outcomes /\ ticket = <<release,stop,dispose>>)
CanFinish == ticket = <<>> => ENABLED Next
NoOverlapDone == ~(overlapped /\ ticket = <<"failed","failed","failed">>)
StableCallbacks == [][
  /\ (release # "active" => release' = release)
  /\ (stop # "-" => stop' = stop)
  /\ (dispose # "-" => dispose' = dispose)
  /\ (ticket # <<>> => UNCHANGED vars)
  /\ (ticket = <<>> /\ ticket' # <<>> => ticket' = <<release,stop,dispose>>)
  ]_vars
===============================================================================
