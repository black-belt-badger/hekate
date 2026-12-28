{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Concurrent
import Control.Monad (unless, forM_, when)
import qualified Data.ByteString as B
import Data.IORef
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape (textField)
import qualified Hekate.Server as Server

data Stage = Notification | Deliberation deriving (Eq,Show)
data Loss = Shut | Quarantine deriving (Eq,Show)
ensure :: Bool -> IO ()
ensure b = unless b (fail "unexpected evidence")
ignore :: Maybe Execution -> Watch a -> IO ()
ignore _ _ = pure ()

-- The same retryable preflight and terminal watch, at adjacent public callbacks.
restoration :: Binding -> Stage -> Loss -> IO ()
restoration via stage loss = do
  let fields = textField "mode"
  Right tool <- pure (display "assign" "assign" fields)
  Right req <- pure (readText "assign" fields "outer")
  Right nested <- pure (readText "assign" fields "nested")
  calls <- newIORef []
  pages <- newIORef (0::Int)
  turns <- newIORef []
  Right svc <- Server.publishInteractive via 0 tool Nothing $ \token mode -> do
    modifyIORef' calls (++[(mode,token)])
    pure (if mode=="nested" then Server.Finish (Server.Return ["accepted"]) else Server.AskAgain "commit")
  let exchange f@(Frame _ b) = do
        when ("tools/list" `B.isInfixOf` b) $ do
          n <- atomicModifyIORef' pages (\i -> (i+1,i+1))
          when (n==3) (fail "controlled preflight loss")
        Server.exchange svc f
      acquire _ f@(Frame _ b) = do
        Response code hs msg <- exchange f
        let close = when ("tools/call" `B.isInfixOf` b && "nested" `B.isInfixOf` b) (fail "nested release lost")
        pure (Incoming code hs (pure (Right msg)) close)
  link <- if via==Http then httpConnection July2026 acquire (pure ()) (pure ()) else fixture exchange
  paused <- newEmptyMVar
  resume <- newEmptyMVar
  final <- newEmptyMVar
  let retry = Just (PreflightFailed TransportLost)
  ((),cleanup) <- withClient (defaults July2026 via (pure 0)) link $ \client -> do
    s <- newSupervisor client
    let lose view = do
          Observation _ (History _ (Awaiting 1) _) PendingRound <- observe view
          case loss of
            Quarantine -> do
              Completed _ (Accepted ["accepted"] _) <- supervise s 10000 LocalTerms nested (const (pure ApproveOnce)) ignore
              putMVar paused view
            Shut -> putMVar paused view >> takeMVar resume
        ask turn = do
          modifyIORef' turns (++[generation (offeredChoice turn)])
          if priorAttempt turn==retry then do
            when (stage==Deliberation) (lose (retainedWatch turn))
            pure StopTrying
          else pure ApproveOnce
        notice kind view = when (kind==retry && stage==Notification) (lose view)
    _ <- forkFinally (supervise s 10000 RemoteTerms req ask notice) (putMVar final)
    _ <- readMVar paused
    when (loss==Quarantine) (readMVar final >> pure ())
  putMVar resume ()
  Right result <- takeMVar final
  latest <- takeMVar paused
  Observation ident h@(History _ (Terminated reason) rows) (Stopped observed) <- observe latest
  ensure (reason==observed && roundIndex ident==1 && effectEvidence h==Correlated)
  ensure (observed==if loss==Shut then ClosedScope else ReconnectRequired)
  let methods=map purpose rows
  ensure (methods==[Discover,List,Invoke,List])
  count <- readIORef calls
  ensure (count==[("outer",Nothing)]++[("nested",Nothing) | loss==Quarantine])
  choices <- readIORef turns
  ensure (choices==[0,1]++[1 | stage==Deliberation])
  let summary :: String
      summary = case result of
        Halted h' e | h==h' && e==reason -> "Halted"
        Completed h' (Failed e Nothing) | h==h' && e==reason -> "Completed Failed"
        _ -> "unexpected"
  ensure (summary==if stage==Notification then "Completed Failed" else "Halted")
  print (via,stage,loss,choices,summary,reason,Stopped observed :: RoundResult (),effectEvidence h,count,show cleanup)

-- Repeat before any effect by holding an unrelated operation on the sole lane.
contention :: Revision -> Binding -> Stage -> IO ()
contention rev via stage = do
  let fields = textField "mode"
  Right tool <- pure (display "assign" "assign" fields)
  Right req <- pure (readText "assign" fields "outer")
  Right other <- pure (readText "assign" fields "other")
  occupied <- newEmptyMVar
  finish <- newEmptyMVar
  held <- newEmptyMVar
  calls <- newIORef []
  Right svc <- Server.publish rev via 0 tool Nothing $ \mode -> do
    modifyIORef' calls (++[mode])
    when (mode=="other") (putMVar occupied () >> takeMVar finish)
    pure (Server.Return ["accepted"])
  link <- fixture (Server.exchange svc)
  paused <- newEmptyMVar
  resume <- newEmptyMVar
  final <- newEmptyMVar
  ((),Clean) <- withClient (defaults rev via (pure 0)) link $ \client -> do
    s <- newSupervisor client
    let hold = do
          Right () <- withInteraction client 10000 other $ \o -> do
            Snapshot _ (Offered t) <- snapshot o
            Just grant <- authorize o t
            Updated <- execute grant
            Snapshot _ (Ended (Accepted ["accepted"] _)) <- snapshot o
            pure ()
          pure ()
        lose view = do
          Observation _ (History _ Fresh []) PendingRound <- observe view
          putMVar paused view
          takeMVar resume
        ask turn = case priorAttempt turn of
          Nothing -> do
            _ <- forkFinally hold (putMVar held)
            takeMVar occupied
            pure ApproveOnce
          Just Contended -> do
            when (stage==Deliberation) (lose (retainedWatch turn))
            pure StopTrying
          _ -> fail "unexpected execution"
        notice kind view = when (kind==Just Contended && stage==Notification) (lose view)
    _ <- forkFinally (supervise s 10000 RemoteTerms req ask notice) (putMVar final)
    _ <- readMVar paused
    putMVar finish ()
    Right () <- takeMVar held
    pure ()
  putMVar resume ()
  Right result <- takeMVar final
  latest <- takeMVar paused
  Observation _ h@(History _ (Terminated ClosedScope) []) (Stopped ClosedScope) <- observe latest
  ensure (effectEvidence h==NotIssued)
  ["other"] <- readIORef calls
  let summary :: String
      summary = case result of
        Halted h' ClosedScope | h==h' -> "Halted"
        Completed h' (Failed ClosedScope Nothing) | h==h' -> "Completed Failed"
        _ -> "unexpected"
  ensure (summary==if stage==Notification then "Completed Failed" else "Halted")
  print (rev,via,stage,summary,ClosedScope,Stopped ClosedScope :: RoundResult (),effectEvidence h)

main :: IO ()
main = forM_ [Notification,Deliberation] $ \stage -> forM_ [Stdio,Http] $ \via -> do
  forM_ [November2025,July2026] $ \rev -> contention rev via stage
  forM_ ([Shut]++[Quarantine | via==Http]) (restoration via stage)
