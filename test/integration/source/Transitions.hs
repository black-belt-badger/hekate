module Transitions (checks) where
import Control.Monad (unless,replicateM)

import Hekate.Client.Runtime
import Hekate.Server.Runtime

checks :: IO ()
checks = do
  let check label ok = unless ok (fail label) >> putStrLn ("PASS " ++ label)
      live = step 1 10
      run = foldl (\(s,es) e -> let (t,more) = live s e in (t,es ++ more)) (Queued,[])
      traceOK events =
        let (s,es) = run events
            count e = length (filter (==e) es)
            wakes = count Deliver + count (Wake NotIssued) + count (Wake PossiblyIssued)
        in count BeginWrite <= 1 && count CancelIssued <= count BeginWrite &&
           (count (Wake NotIssued) == 0 || count BeginWrite == 0) &&
           wakes == fromEnum (elem s [Answered,Stopped,Cancelling]) &&
           (notElem s [Answered,Stopped] || all (\e -> live s e == (s,[])) [minBound..maxBound])
      serverOK events =
        let ss = scanl server Running events
            pairs = zip ss (drop 1 ss)
        in length (filter (==(Prepared,Committed)) pairs) <= 1 &&
           all (\(s,t) -> notElem s [Finished,Suppressed,Broken] || s == t) pairs
  check "one write" (live Held Issue == (Writing,[BeginWrite]))
  check "writer completion" (live Writing Written == (Sent,[]))
  check "normal reply" (live Sent Reply == (Answered,[Deliver]))
  check "close queued" (live Queued Close == (Stopped,[Wake NotIssued]))
  check "abandon running" (server Running Abandon == Suppressed)
  check "successful flush" (foldl server Running [EncodeFrame,Commit,Flushed] == Finished)
  check "late timer cannot authorize claim or issue"
    (step 10 10 Queued Claim == (Stopped,[Wake NotIssued]) &&
     step 11 10 Held Issue == (Stopped,[Wake NotIssued]))
  check "reserved then cancelled suppresses both frames"
    (run [Claim,Cancel,Issue,Written] == (Stopped,[Wake NotIssued]))
  check "issued cancellation ordered after write"
    (run [Claim,Issue,Cancel] == (Cancelling,[BeginWrite,Wake PossiblyIssued]) &&
     run [Claim,Issue,Cancel,Written] == (Stopped,[BeginWrite,Wake PossiblyIssued,CancelIssued]))
  check "connection death drops pending cancellation"
    (run [Claim,Issue,Cancel,Close,Written] == (Stopped,[BeginWrite,Wake PossiblyIssued]))
  check "early reply" (run [Claim,Issue,Reply,Written] == (Answered,[BeginWrite,Deliver]))
  check "commit or suppress" (server Prepared Abandon == Suppressed &&
    server Committed Abandon == Committed && server Committed WriteFailed == Broken)
  check "117649 six-event client traces" (all traceOK (replicateM 6 [minBound..maxBound]))
  check "15625 six-event server traces" (all serverOK (replicateM 6 [minBound..maxBound]))
