{-# LANGUAGE OverloadedStrings #-}
-- A public consumer. Every call goes to an actual in-memory November service.
module Main where

import Control.Concurrent
import Control.Exception
import Control.Monad (forM_,unless,when)
import Data.Aeson (Value(..),object,(.=))
import qualified Data.ByteString.Char8 as B
import Data.IORef
import GHC.Conc (threadStatus,ThreadStatus(..),BlockReason(..))
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape (noArguments)
import qualified Hekate.Server as Server

data Mode = Serial | InvalidFirst | InvalidLast | Lost | Expired | FailedRelease
          | DuringRelease | AfterReturn | NextOperation | AfterClose
          | Overlap | Reversed | BadWhileBusy | LostWhileBusy | ExpiredWhileBusy | ReleaseWhileBusy
          | LastSlot | Full | Excess | Join | JoinFault | JoinLate | JoinInterrupted
          deriving (Eq,Show,Enum,Bounded,Ord)

-- Wait until the parent is actually blocked on its join. No scheduling sleeps.
awaitJoin :: ThreadId -> IO ()
awaitJoin tid = do
  state <- threadStatus tid
  case state of
    ThreadBlocked BlockedOnMVar -> pure ()
    ThreadFinished -> fail "parent exited during release"
    ThreadDied -> fail "parent died during release"
    _ -> yield >> awaitJoin tid

main :: IO ()
main = forM_ [minBound..maxBound] run

run :: Mode -> IO ()
run mode = do
  Right def <- pure (display "hello" "Greeting" noArguments)
  Right req <- pure (readText "hello" noArguments ())
  calls <- newIORef (0::Int)
  Right svc <- Server.publish November2025 Http 0 def Nothing $ \() ->
    modifyIORef' calls (+1) >> pure (Server.Return ["accepted"])
  ready <- newEmptyMVar
  resume <- newEmptyMVar
  finished <- newEmptyMVar
  leaving <- newEmptyMVar
  tracked <- newIORef Nothing
  saved <- newIORef (pure ())
  posted <- newIORef []
  retired <- newIORef []
  denied <- newIORef []
  let note ref x = atomicModifyIORef' ref (\xs -> (xs++[x],()))
      reply n = object ["jsonrpc" .= String "2.0","id" .= (n::Int),"result" .= object []]
      busy = mode>=Overlap && mode<=LastSlot
      joining = mode>=Join
      late = mode>=DuringRelease && mode<=AfterClose
      first = case mode of Reversed -> 2; LastSlot -> 8; _ -> 1
      second = if mode==LastSlot then 9 else 3-first
      expiry = mode==Expired || mode==ExpiredWhileBusy
      releaseFault = mode==FailedRelease || mode==ReleaseWhileBusy
      lost = mode==Lost || mode==LostWhileBusy
      bad n = (n==1 && mode `elem` [InvalidFirst,BadWhileBusy]) || (n==2 && mode==InvalidLast)
      code n | expiry = 404
             | bad n = 200
             | otherwise = 202
      post value = do
        [n] <- pure [i | i <- [1..9], reply i==value]
        note posted n
        when expiry (Server.expireSession svc)
        let release = do
              when ((busy || joining) && n==first) (putMVar ready () >> takeMVar resume)
              note retired n
              when releaseFault (fail "release failed")
            entity = pure (if lost then Left ReadFailure else Right B.empty)
        pure (ControlPost (code n) [] entity release)
      readParent respond answer = do
        let child n = respond (reply n) `catch` (\(_::IOException) -> note denied n)
            forkOne = do
              _ <- forkFinally (child first) (putMVar finished)
              takeMVar ready
        if busy then do
          when (mode==LastSlot) (mapM_ child [1..7])
          forkOne
          child second `finally` putMVar resume ()
          takeMVar finished >>= either throwIO pure
          child 3
        else if joining then do
          when (mode==JoinLate) (writeIORef saved (child 77))
          forkOne
          putMVar leaving ()
          when (mode==JoinFault) (fail "reader failed")
        else if late then writeIORef saved (child 1)
        else if mode==Full || mode==Excess then mapM_ child [1..if mode==Full then 8 else 9]
        else child 1 >> child 2
        pure (Right answer)
      dispatch _ frame@(Frame _ raw) = do
        Response c hs bytes <- Server.exchange svc frame
        let parent = do
              note retired 0
              when (mode==DuringRelease) (readIORef saved >>= id)
        if "tools/call" `B.isInfixOf` raw
          then pure (Interactive c hs (\f -> readParent f bytes) post parent)
          else do
            when (mode==NextOperation && "tools/list" `B.isInfixOf` raw) (readIORef saved >>= id)
            pure (Incoming c hs (pure (Right bytes)) (pure ()))
      expectedIDs
        | late = []
        | mode==Full || mode==Excess || mode==LastSlot = [1..8]
        | busy || joining = [first]
        | mode==Serial || mode==InvalidLast = [1,2]
        | otherwise = [1]
      failure | mode `elem` [InvalidFirst,InvalidLast,BadWhileBusy] = Just InvalidEnvelope
              | expiry = Just SessionExpired
              | releaseFault = Just ReleaseFailure
              | mode==JoinInterrupted = Just Interrupted
              | busy || lost || mode==Excess || mode==JoinFault = Just BodyLost
              | otherwise = Nothing
      control n =
        let diagnosis | expiry = Just SessionExpired
                      | bad n = Just InvalidEnvelope
                      | lost = Just BodyLost
                      | otherwise = Nothing
        in Control (Number (fromIntegral n)) (Just (code n)) diagnosis
                   (Just (if releaseFault then ReleaseFailed else Released)) True Nothing
                   (if expiry then Nothing else Just (maybe (Right ()) Left diagnosis))
  link <- httpConnection November2025 dispatch (pure ()) (pure ())
  (history,cleanup) <- withClient (standardSettings November2025 Http) link $ \client -> do
    end <- deadlineAfter 10000
    m <- newSupervisor client
    let invoke = supervise m end RemoteTerms req
                   (\t -> writeIORef tracked (Just (retainedWatch t)) >> pure ApproveOnce) (\_ _ -> pure ())
    result <- if not joining then try @SomeException invoke else do
      done <- newEmptyMVar
      tid <- forkFinally invoke (putMVar done)
      takeMVar leaving
      awaitJoin tid
      when (mode==JoinLate) (readIORef saved >>= id)
      when (mode==JoinInterrupted) $ do
        throwTo tid UserInterrupt
        awaitJoin tid
        throwTo tid ThreadKilled
        awaitJoin tid
      [] <- readIORef retired
      putMVar resume ()
      takeMVar finished >>= either throwIO pure
      takeMVar done
    Just view <- readIORef tracked
    Observation _ h disposition <- observe view
    case result of
      Left err | mode==JoinInterrupted && fromException err==Just UserInterrupt &&
                 disposition==Stopped Interrupted -> pure ()
      Right (Completed history' outcome) | h==history' && disposition==Settled outcome ->
        case outcome of
          Accepted ["accepted"] _ | failure==Nothing -> pure ()
          Failed why _ | Just why==failure -> pure ()
          _ -> fail (show (mode,outcome))
      _ -> fail (show (mode,either displayException (const "unexpected settlement") result,h,disposition))
    when (mode==AfterReturn) (readIORef saved >>= id)
    when (mode==NextOperation) $ do
      Right () <- withReviewed client end req (\_ _ -> pure ())
      pure ()
    pure h
  when (mode==AfterClose) (readIORef saved >>= id)
  Just view <- readIORef tracked
  Observation _ settled _ <- observe view
  count <- readIORef calls
  sent <- readIORef posted
  releases <- readIORef retired
  rejected <- readIORef denied
  let History _ phase rows = history
      clean = case cleanup of Clean -> not releaseFault; Quarantined ReleaseFailed Clean -> releaseFault; _ -> False
  [r] <- pure [row | row<-rows, purpose row==Invoke]
  unless (clean && count==1 && sent==expectedIDs && releases==sent++[0] &&
          (mode/=JoinLate || rejected==[77]) &&
          (not late || rejected==[1]) && (not busy || (second `elem` rejected && 3 `elem` rejected)) &&
          (mode/=Excess || rejected==[9]) && history==settled &&
          phase==maybe Complete Terminated failure && cause r==failure && not (pending r) &&
          effectEvidence history==(if failure==Nothing then Correlated else PossiblyIssued) &&
          status r==Just 200 && exchangeRelease r==Just Released &&
          controls r==map control (reverse sent) && recovery r==(if expiry then Just Recovered else Nothing) &&
          length [() | row<-rows,purpose row==Recover]==fromEnum expiry)
    (fail (show (mode,count,sent,releases,rejected,cleanup,history,settled)))
  print (mode,phase,sent,releases,rejected,cleanup)
