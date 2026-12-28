{-# LANGUAGE OverloadedStrings #-}
-- A public consumer. The parent stays parked until the owner has returned,
-- except in the promotion-first controls. No scheduler delays decide the order.
module Main where

import Control.Concurrent
import Control.Exception (AsyncException(ThreadKilled), fromException, throwIO)
import Control.Monad (forM_, unless, when)
import Data.Aeson (Value(String), object, (.=))
import qualified Data.ByteString as B
import Data.IORef
import System.IO.Error (ioeGetErrorString, isUserError)
import Checkout
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import qualified Hekate.Client as Client
import qualified Hekate.Server as Server
import SellerPolicy

data Gate = Releasing | Sampling Binding deriving (Eq,Show)
data Scenario = PromoteFirst | SealOnly | Rotate | Expire | CloseEndpoint
              | RotateClosed | ExpireRotated | CancelWorker
              | BreakRelease | AllBlocked | BreakClock deriving (Eq,Show)

main :: IO ()
main = forM_ [Releasing, Sampling Http, Sampling Stdio] $ \gate -> do
  let common = [(PromoteFirst,Abandoned), (SealOnly,Abandoned), (Rotate,ContextChanged),
                (Expire,Deadline), (CloseEndpoint,ClosedScope), (RotateClosed,ContextChanged),
                (ExpireRotated,Deadline), (CancelWorker,Interrupted)]
      extra = case gate of
        Releasing -> [(BreakRelease,ReconnectRequired), (AllBlocked,ReconnectRequired)]
        Sampling _ -> [(BreakClock,ClockFailure)]
  forM_ (common ++ extra) $ \(scenario,expected) -> trial gate scenario expected

trial :: Gate -> Scenario -> Cause -> IO ()
trial gate scenario expected = do
  let via = case gate of Releasing -> Http; Sampling b -> b
      label = show gate ++ " " ++ show scenario
      check ok why = unless ok (fail (label ++ " " ++ why))
      closeBeforeResume = scenario `elem` [CloseEndpoint,RotateClosed,AllBlocked]
      releaseFault = scenario `elem` [BreakRelease,AllBlocked]
      released | releaseFault = ReleaseFailed
               | scenario == CancelWorker && gate == Releasing = ReleaseInterrupted
               | otherwise = Released
      raw = object ["resultType" .= String "input_required", "requestState" .= String "review-1"]
      cutoff = 30000
  ctx <- newContext
  effects <- newIORef 0
  server <- seller via "single" effects
  Right req <- pure (orderRequest (Basket "north" 3 250))
  reached <- newEmptyMVar
  resume <- newEmptyMVar
  done <- newEmptyMVar
  clock <- newIORef 0
  samples <- newIORef (Nothing :: Maybe Int)
  let park = putMVar reached () >> takeMVar resume
      sample = do
        -- After tools/call, the first sample checks receipt and the next
        -- checks promotion. Verify Retiring independently before proceeding.
        index <- atomicModifyIORef' samples (\x -> (fmap (+1) x,x))
        when (index == Just 1) $ do
          park
          when (scenario == BreakClock) (fail "promotion sample failed")
        readIORef clock
      cfg = usingContext ctx ((defaults July2026 via sample)
               {Client.releaseGraceUs=5000000, Client.closeGraceUs=10000})
      exchange frame@(Frame _ body) = do
        response <- Server.exchange server frame
        let call = B.isInfixOf "tools/call" body
        when (call && gate /= Releasing) (writeIORef samples (Just 0))
        pure (call,response)
  link <- case gate of
    Releasing -> httpConnection July2026 (\_ frame -> do
      (call,Response code hs msg) <- exchange frame
      let release = when call $ do
            park
            when releaseFault (fail "release failed")
      pure (Incoming code hs (pure (Right msg)) release)) (pure ()) (pure ())
    Sampling _ -> fixture (fmap snd . exchange)
  let finish tid = do
        when (scenario `elem` [Rotate,RotateClosed,ExpireRotated,AllBlocked]) (rotate ctx)
        when (scenario `elem` [Expire,ExpireRotated,AllBlocked]) (writeIORef clock cutoff)
        if scenario == CancelWorker then killThread tid else putMVar resume ()
        result <- takeMVar done
        case (scenario,result) of
          (CancelWorker,Left e) | fromException e == Just ThreadKilled -> pure ()
          (BreakClock,Left e) | Just err <- fromException e, isUserError err,
                                ioeGetErrorString err == "promotion sample failed" -> pure ()
          (_,Left e) -> throwIO e
          (_,Right x) -> check (x == Updated && scenario `notElem` [CancelWorker,BreakClock])
                               ("unexpected worker return " ++ show x)
      retiring v = do
        Observation rid (History _ (Retiring 1) _) PendingRound <- observe v
        check (roundIndex rid == 0) "wrong parent"
  ((finishAfterClose,inspect),cleanup) <- withClient cfg link $ \client -> do
    Right (tid,owner,parent) <- withInteraction client cutoff req $ \o -> do
      (Snapshot _ (Offered t),v) <- snapshotAndWatch o
      Just w <- authorize o t
      worker <- forkFinally (execute w) (putMVar done)
      takeMVar reached
      retiring v
      when (scenario == PromoteFirst) $ do
        finish worker
        Snapshot _ (Offered next) <- snapshot o
        check (generation next == 1) "missing live successor"
        Observation _ (History _ (Awaiting 1) _) (HandedOff 1) <- observe v
        pure ()
      pure (worker,o,v)
    unless (scenario == PromoteFirst) $ do
      retiring parent
      unless closeBeforeResume (finish tid)
    let inspectParent = do
          Observation rid h@(History _ phase rows) verdict <- observe parent
          check (phase == Terminated expected) ("expected " ++ show expected ++ ", got " ++ show phase)
          check (map purpose rows == [Discover,List,Invoke] && effectEvidence h == Correlated
                 && all (not . pending) rows && exchangeRelease (last rows) == Just released)
                ("wrong receipts " ++ show rows)
          (Snapshot current state,latest) <- snapshotAndWatch owner
          Observation finalId _ _ <- observe latest
          check (h == current) "journal changed after join"
          case (scenario,verdict,state) of
            (PromoteFirst,HandedOff 1,Ended (Failed Abandoned Nothing)) ->
              check (roundIndex finalId == 1 && finalId /= rid) "wrong abandoned child"
            (_,Settled (Failed why (Just original)),Ended (Failed why' (Just original'))) ->
              check (scenario /= PromoteFirst && finalId == rid && why == expected && why' == expected
                     && original == raw && original' == raw) "lost parent, cause or raw response"
            _ -> fail (label ++ " unexpected handoff " ++ show verdict)
    pure (when closeBeforeResume (retiring parent >> finish tid),inspectParent)
  -- A closed endpoint cannot dispose the occupied lane before the worker exits.
  when closeBeforeResume $ case cleanup of
    Pending _ -> pure ()
    _ -> fail (label ++ " premature disposal")
  finishAfterClose
  settled <- awaitCleanup cleanup
  case settled of
    Clean -> check (released == Released) "missing quarantine"
    Quarantined reason Clean -> check (reason == released && released /= Released) "wrong quarantine"
    _ -> fail (label ++ " cleanup " ++ show settled)
  inspect
  n <- readIORef effects
  check (n == 0) "unexpected final seller effect"
  let disposition = if scenario == PromoteFirst then "HandedOff 1, child Abandoned" else show expected
  putStrLn ("PASS handoff " ++ label ++ " " ++ disposition ++ " " ++ show settled)
