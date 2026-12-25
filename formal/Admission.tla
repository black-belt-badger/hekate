--------------------------- MODULE Admission ---------------------------
EXTENDS Reviewed
\* Service projection for one matching intent, including direct writers.
\* Keep the reviewed client's receipt transition. The client scheduling
\* variables are fixed here and explored separately under SpecR.
VARIABLES profile, ticketKey, opKey, stage, attempt, denied
keys == <<ticketKey,opKey>>
state == <<allvars,profile,keys,stage,attempt,denied>>
\* Pairs of compact JSON bytes and counts of short escapes which grow by
\* four bytes in the lookup encoder. The stored row budget is separate.
Key == {<<5,0>>, <<24003,0>>, <<24003,12000>>, <<20484,10239>>,
        <<20485,10239>>, <<61440,0>>, <<61441,0>>,
        <<30679,0>>, <<30680,0>>, <<30681,0>>, <<30680,7690>>,
        <<30680,7691>>, <<61355,0>>, <<61356,0>>, <<61361,0>>, <<61362,0>>}
Charge(k) == k[1] + 4*k[2]
Fits(k) == Charge(k) <= 61440
Readable(k) == Charge(k) + 4096 <= 65536
\* A level outside the July enum is opaque on November requests.
Mode == {"ok","token","level","null"}
Valid(m) == m = "ok" \/ ((profile = "nov" \/ Fault = "level") /\ m = "level")
StartStage == IF profile = "nov" THEN "init" ELSE "claim"
InitA ==
  /\ InitR /\ remote = "A"
  /\ profile \in {"nov","jul"} /\ ticketKey \in Key /\ opKey \in Key
  /\ stage \in {"import",StartStage,"legacy"}
  /\ stage = "legacy" => profile = "jul"
  /\ attempt = "none" /\ denied = {}
\* A legacy ticket or outstanding offer can predate today's admission rule.
Final == stage \in {"offer","legacy"} \/ (profile = "nov" /\ stage = "claim")
BudgetOK ==
  /\ (IF Fault = "ticket" /\ profile = "nov" THEN ticketKey[1] <= 61440 ELSE Fits(ticketKey))
  /\ (IF Fault = "operation" /\ profile = "nov" THEN opKey[1] <= 61440 ELSE Fits(opKey))
  /\ (Fault = "row" \/ ticketKey[1] + opKey[1] + 80 <= 61440)
Accept(m) ==
  /\ ~(Fault = "dispatch" /\ m = "level")
  /\ (Valid(m) \/ (Fault = "pair" /\ stage = "init")
       \/ (Fault = "open" /\ profile = "jul" /\ stage = "claim")
       \/ (Fault = "final" /\ Final))
  /\ (stage = "init" \/ BudgetOK
       \/ (Fault = "offer" /\ profile = "jul" /\ stage = "claim")
       \/ (Fault = "legacy" /\ stage = "legacy"))
\* A 16-byte ASCII title and one version digit cost 79 other bytes on
\* import, or 80 excluding both quoted keys after assignment to Ada.
Import ==
  /\ stage = "import" /\ (Fits(ticketKey) \/ Fault = "import")
  /\ (Fault = "initial" \/ ticketKey[1] + 79 <= 61440)
  /\ stage' = StartStage /\ attempt' = "imported"
  /\ UNCHANGED <<allvars,denied>>
\* Omitted metadata and extension objects are both well formed.
\* A malformed initialized notification cannot authorize normal traffic.
Notify(good) ==
  /\ stage = "starting"
  /\ attempt' = IF good THEN "ready" ELSE "badReady"
  /\ stage' = IF good \/ Fault = "ready" THEN "claim" ELSE "starting"
  /\ denied' = IF good THEN denied ELSE denied \cup {"starting"}
  /\ UNCHANGED allvars
Submit(m) ==
  /\ (stage \in {"init","claim","offer","legacy"} \/
      (Fault = "bypass" /\ stage = "starting" /\ m = "ok"))
  /\ attempt' = m
  /\ IF Accept(m) THEN
        /\ denied' = denied
        /\ IF Final THEN
             /\ stage' = "committed"
             /\ outcome' \in CASE Fault = "lossOnly" -> {"lostAfter"}
                              [] Fault = "replyOnly" -> {"accepted"}
                              [] OTHER -> {"lostAfter","accepted"}
             /\ settled' = IF outcome' = "lostAfter" THEN "uncertain" ELSE "confirmed"
             /\ UNCHANGED <<vars,remote,bound,seen,bad,receipt>>
           ELSE
             /\ stage' = IF stage = "init" THEN "starting" ELSE "offer"
             /\ UNCHANGED allvars
     ELSE
        /\ denied' = denied \cup {stage}
        /\ stage' = IF Fault = "spend" /\ stage = "offer" THEN "claim" ELSE stage
        /\ UNCHANGED allvars
ReadBack == /\ stage = "committed" /\ Readable(ticketKey) /\ Readable(opKey)
            /\ Check /\ UNCHANGED <<attempt,stage,denied>>
NextA == /\ UNCHANGED <<profile,keys>>
         /\ (Import \/ (\E good \in BOOLEAN :
                (Fault # "skipReady" \/ ~good \/ attempt # "level") /\ Notify(good))
             \/ (\E m \in Mode : Submit(m)) \/ ReadBack)
SpecA == InitA /\ [][NextA]_state
\* State the limits independently of Fits, BudgetOK, Valid and Accept.
Allowed(m) == IF profile = "jul" THEN m = "ok" ELSE m \in {"ok","level"}
ProfileSafe == \A m \in Mode : Valid(m) = Allowed(m)
RowFits == ticketKey[1] + opKey[1] <= 61360
RowSafe == stage \in {"offer","committed"} => RowFits
\* Test actual dispatch through the entire transition relation, including the
\* original November exception for opaque logging levels. No call to Accept.
RequestExact ==
  LET target == IF stage = "init" THEN "starting" ELSE
                IF stage = "claim" /\ profile = "jul" THEN "offer" ELSE "committed"
      room == Readable(ticketKey) /\ Readable(opKey) /\ RowFits
  IN stage \in {"init","claim","offer","legacy"} =>
       \A m \in {"ok","level","null","token"} :
         (ENABLED (NextA /\ attempt' = m /\ stage' = target))
           <=> (Allowed(m) /\ (stage = "init" \/ room))
NoBypass == [][stage = "starting" =>
  (UNCHANGED allvars /\ (stage' = "starting" \/ (stage' = "claim" /\ attempt' = "ready")))]_state
InitialFits == ticketKey[1] <= 61361
ImportSafe == attempt = "imported" => Readable(ticketKey)
InitialSafe == attempt = "imported" => InitialFits
ImportEnabled == (stage = "import" /\ InitialFits /\ Readable(ticketKey)) => ENABLED Import
ReadyViaNext == stage = "starting" =>
  ENABLED (NextA /\ stage' = "claim" /\ attempt' = "ready"
           /\ UNCHANGED <<allvars,denied,profile,keys>>)
ReadySafe == attempt = "badReady" => stage = "starting"
ReadyEnabled == stage = "starting" => ENABLED (Notify(TRUE) /\ stage' = "claim")
OfferSafe == stage = "offer" => (Readable(ticketKey) /\ Readable(opKey))
CommitSafe == stage = "committed" => (Readable(ticketKey) /\ Readable(opKey))
ReadEnabled == (stage = "committed" /\ settled = "uncertain") => ENABLED ReadBack
MetadataSafe == [][(attempt' \in Mode /\ ~Allowed(attempt')) =>
                      UNCHANGED <<stage,allvars>>]_state
RejectionSafe == [][(attempt' \in Mode /\ stage \in {"init","claim","offer","legacy"} /\
                      (~Allowed(attempt') \/ (stage # "init" /\
                        ~(Readable(ticketKey) /\ Readable(opKey) /\ RowFits)))) => UNCHANGED <<stage,allvars>>]_state
Once == [][stage = "committed" => stage' = "committed"]_state
\* Reaching committed alone could hide a missing return path. Check
\* each allowed request, each outcome and each supported receipt read.
AtWrite == (profile = "nov" /\ stage = "claim") \/ stage \in {"offer","legacy"}
BothReturns == (AtWrite /\ (Readable(ticketKey) /\ Readable(opKey) /\ RowFits)) =>
  \A m \in (IF profile="nov" THEN {"ok","level"} ELSE {"ok"}) :
    \A r \in {"accepted","lostAfter"} :
      ENABLED (NextA /\ attempt'=m /\ stage'="committed" /\ outcome'=r)
Classify == (stage="committed") =>
   IF outcome="accepted" THEN receipt="unread" /\ settled="confirmed"
   ELSE /\ outcome="lostAfter"
        /\ CASE receipt="unread" -> settled="uncertain"
             [] receipt="matched" -> settled="verified"
             [] OTHER -> receipt \in {"identity","conflict"} /\ settled="unresolved"
AllReads == (stage="committed" /\ settled="uncertain") =>
  \A r \in {"identity","conflict","matched"} : ENABLED (NextA /\ receipt'=r)
NoJointEdge == ~(stage = "committed" /\ ticketKey[1]+opKey[1] = 61360
                 /\ Charge(ticketKey) = 61440 /\ Charge(opKey) = 61440
                 /\ settled = "verified" /\ {"claim","offer"} \subseteq denied)
NoInitialEdge == ~(attempt = "imported" /\ ticketKey[1] = 61361)
NoReadyRecovery == ~(profile = "nov" /\ "starting" \in denied /\ settled = "verified")
NoRetryJuly == ~(profile = "jul" /\ {"claim","offer"} \subseteq denied /\
                 receipt = "matched" /\ settled = "verified")
NoRetryNovember == ~(profile = "nov" /\ {"init","claim"} \subseteq denied /\
                     receipt = "matched" /\ settled = "verified")
NoTabPair == ~(keys = <<<<24003,0>>,<<24003,0>>>> /\ stage = "committed")
NoBoundary == ~(Charge(ticketKey) = 61440 /\ attempt = "imported")
NoLegacyRefusal == ~("legacy" \in denied /\ ~Readable(opKey) /\ attempt = "ok")
DatedImport == [][(stage = "import" /\ stage' # "import") =>
    stage' = (IF profile = "nov" THEN "init" ELSE "claim")]_state
SuccessfulImport == [][(stage = "import" /\ attempt' = "imported") =>
    stage' = (IF profile = "nov" THEN "init" ELSE "claim")]_state
DatedImportEnabled == (stage = "import" /\ InitialFits /\ Readable(ticketKey)) =>
    ENABLED (NextA /\ attempt' = "imported" /\
             stage' = (IF profile = "nov" THEN "init" ELSE "claim"))
==============================================================================
