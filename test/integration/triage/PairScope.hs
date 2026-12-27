{-# LANGUAGE OverloadedStrings #-}
-- Exact Triage pair/drive/inspect, a real MCP publisher and a finite buffered adapter.
import Control.Concurrent
import Control.Exception
import Control.Monad
import qualified Data.ByteString.Char8 as B
import Data.IORef
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape
import qualified Hekate.Server as Server
import qualified Queue as Q
import qualified Supervisor as S

data OtherRead = OtherRead deriving Show
instance Exception OtherRead

data Schedule = Once | Twice | Synchronous deriving (Show,Eq,Enum,Bounded)

main :: IO ()
main = forM_ [July2026,November2025] $ \rev -> forM_ [Stdio,Http] $ \via ->
  forM_ [minBound..maxBound] $ \schedule -> do
    Right output <- pure (record @Q.TicketRow ["ticket","title","version","assignee","operation"])
    Right def <- pure (structured "queue.get" "Read ticket" (textField "ticket") output)
    Right one <- pure (portable 1)
    Right svc <- Server.publish rev via 0 def Nothing $ \key -> pure (Server.Return (Q.TicketRow key "Review" one "" ""))
    entered <- newEmptyMVar
    right <- newEmptyMVar
    blocked <- newEmptyMVar @()
    retiring <- newEmptyMVar
    cleaned <- newEmptyMVar
    calls <- newIORef (0::Int)
    events <- newIORef ([]::[String])
    let note name = atomicModifyIORef' events (\xs -> (xs++[name],()))
        readBack _ f@(Frame _ raw) = do
          answer <- Server.exchange svc f
          when (B.isInfixOf "tools/call" raw) $ do
            modifyIORef' calls (+1)
            (putMVar entered () >> takeMVar blocked) `finally`
              (note "retiring" >> putMVar retiring () >> threadDelay 300000 >> note "released" >> putMVar cleaned ())
          pure answer
    link <- connection rev via readBack (note "stop") (note "dispose")
    exits <- newEmptyMVar
    let run = withClient (standardSettings rev via) link $ \client -> do
          end <- deadlineAfter 10000
          manager <- newSupervisor client
          let query key = do
                Right req <- pure (Q.inspect key)
                S.drive via manager end LocalTerms key Nothing (const (pure S.Allow)) req
              second = do
                readMVar entered
                putMVar right ()
                if schedule == Synchronous then throwIO OtherRead else query "B"
          S.pair (query "A") second
             `finally` note "pair-exit"
    tid <- forkFinally run (putMVar exits)
    takeMVar right
    unless (schedule == Synchronous) (throwTo tid UserInterrupt)
    takeMVar retiring
    when (schedule /= Once) (throwTo tid ThreadKilled)
    result <- takeMVar exits
    cleanup <- awaitCompletion (completion link)
    takeMVar cleaned
    trace <- readIORef events
    n <- readIORef calls
    let original = case result of
          Left e | schedule == Synchronous, Just OtherRead <- fromException e -> True
                 | schedule /= Synchronous -> fromException e == Just UserInterrupt
          _ -> False
    unless (original && n == 1 && show cleanup == "Clean" &&
            trace == ["retiring","released","pair-exit","stop","dispose"])
      (fail (show (schedule,original,trace,n,cleanup)))
    print (rev,via,schedule,trace,n,show cleanup)
