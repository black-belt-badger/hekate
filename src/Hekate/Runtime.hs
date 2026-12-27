{-# LANGUAGE OverloadedStrings #-}
-- Internal reference decisions. Each step samples the clock in the owning scheduler.
module Hekate.Runtime where
import Control.DeepSeq (NFData)
import GHC.Generics (Generic)
data Evidence = NotIssued | PossiblyIssued | Correlated deriving (Eq,Show,Generic)
instance NFData Evidence

data State = Queued | Held | Writing | Sent | Cancelling | Answered | Stopped
  deriving (Eq,Show,Enum,Bounded)
data Event = Claim | Issue | Written | Reply | Cancel | Expire | Close
  deriving (Eq,Show,Enum,Bounded)
data Effect = BeginWrite | Deliver | Wake Evidence | CancelIssued deriving (Eq,Show)

step :: Integer -> Integer -> State -> Event -> (State,[Effect])
step now deadline s e
  | elem s [Queued,Held] && elem e [Claim,Issue] && now >= deadline = (Stopped,[Wake NotIssued])
step _ _ Queued Claim = (Held,[])
step _ _ Held Issue = (Writing,[BeginWrite])
step _ _ Writing Written = (Sent,[])
step _ _ Cancelling Written = (Stopped,[CancelIssued])
step _ _ Cancelling Reply = (Stopped,[])
step _ _ Cancelling Close = (Stopped,[])
step now deadline s Reply | elem s [Writing,Sent] && now >= deadline =
  (Stopped,[Wake PossiblyIssued])
step _ _ s Reply | elem s [Writing,Sent] = (Answered,[Deliver])
step _ _ s e | elem e [Expire,Cancel,Close] = case s of
  Queued -> (Stopped,[Wake NotIssued])
  Held -> (Stopped,[Wake NotIssued])
  Writing | e /= Close -> (Cancelling,[Wake PossiblyIssued])
  Writing -> (Stopped,[Wake PossiblyIssued])
  Sent -> (Stopped,Wake PossiblyIssued : [CancelIssued | e /= Close])
  _ -> (s,[])
step _ _ s _ = (s,[])

data Server = Running | Prepared | Committed | Finished | Suppressed | Broken
  deriving (Eq,Show,Enum,Bounded)
data Signal = EncodeFrame | Commit | Flushed | Abandon | WriteFailed
  deriving (Eq,Show,Enum,Bounded)
server :: Server -> Signal -> Server
server Running EncodeFrame = Prepared
server Prepared Commit = Committed
server Committed Flushed = Finished
server s Abandon | elem s [Running,Prepared] = Suppressed
server s WriteFailed | elem s [Running,Prepared,Committed] = Broken
server s _ = s

-- July graceful completion is preferred. Tolerate a peer cancellation once.
data Subscription = Opening | Active | Completed | Cancelled | Lost deriving (Eq,Show)
data Notice = Acknowledged | Update | Graceful | PeerCancelled | Disconnected deriving (Eq,Show)
observe :: Subscription -> Notice -> (Subscription,Bool)
observe Opening Acknowledged = (Active,False)
observe Active Update = (Active,True)
observe Active Graceful = (Completed,True)
observe s PeerCancelled | elem s [Opening,Active] = (Cancelled,True)
observe s Disconnected | elem s [Opening,Active] = (Lost,True)
observe s _ = (s,False)
