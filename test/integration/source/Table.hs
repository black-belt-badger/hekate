module Table (verify) where

import Control.Monad (unless)

import Hekate.Client.Runtime
import Hekate.Server.Runtime

-- Independent decision table for a live deadline. Cells enumerate meaningful
-- events, all other events preserve state. The proposed correction for the
-- known late cancellation settles the control decision without waking twice.
client :: State -> [(Event,(State,[Effect]))]
client Queued = (Claim,(Held,[])) : withdraw
client Held = (Issue,(Writing,[BeginWrite])) : withdraw
client Writing =
  [(Written,(Sent,[])),(Reply,(Answered,[Deliver])),(Cancel,defer),(Expire,defer),(Close,lost)]
  where defer = (Cancelling,[Wake PossiblyIssued])
client Sent = [(Reply,(Answered,[Deliver])),(Cancel,notify),(Expire,notify),(Close,lost)]
  where notify = (Stopped,[Wake PossiblyIssued,CancelIssued])
client Cancelling =
  [(Written,(Stopped,[CancelIssued])),(Close,(Stopped,[])),(Reply,(Stopped,[]))]
client Answered = []
client Stopped = []

withdraw :: [(Event,(State,[Effect]))]
withdraw = [(e,(Stopped,[Wake NotIssued])) | e <- [Cancel,Expire,Close]]

lost :: (State,[Effect])
lost = (Stopped,[Wake PossiblyIssued])

replies :: Server -> [(Signal,Server)]
replies Running = [(EncodeFrame,Prepared),(Abandon,Suppressed),(WriteFailed,Broken)]
replies Prepared = [(Commit,Committed),(Abandon,Suppressed),(WriteFailed,Broken)]
replies Committed = [(Flushed,Finished),(WriteFailed,Broken)]
replies Finished = []
replies Suppressed = []
replies Broken = []

verify :: IO ()
verify = do
  let cs = [(s,e) | s <- [minBound..maxBound],e <- [minBound..maxBound]]
      ss = [(s,e) | s <- [minBound..maxBound],e <- [minBound..maxBound]]
      cd = [(s,e,actual,want) | (s,e) <- cs, let actual = step 1 10 s e,
            let want = maybe (s,[]) id (lookup e (client s)),actual /= want]
      sd = [(s,e,actual,want) | (s,e) <- ss, let actual = server s e,
            let want = maybe s id (lookup e (replies s)),actual /= want]
  putStrLn ("client cells " ++ show (length cs) ++ ", differences " ++ show cd)
  putStrLn ("server cells " ++ show (length ss) ++ ", differences " ++ show sd)
  unless (null cd && null sd)
    (fail "reviewed table changed")
