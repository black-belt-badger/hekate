module Hekate.Server.Runtime where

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
