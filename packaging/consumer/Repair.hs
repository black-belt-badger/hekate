{-# LANGUAGE OverloadedStrings #-}
-- Every acquired response must retire before the next dispatch.
module Main where

import Control.Concurrent (forkFinally, killThread, myThreadId, newEmptyMVar, putMVar, takeMVar)
import Control.Exception (SomeException, AsyncException(ThreadKilled), fromException, finally, try, throwIO)
import Control.Monad (unless, forM_, when)
import qualified Data.ByteString as B
import Data.IORef
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import qualified Hekate.Client as Client
import Hekate.Shape (textField)
import qualified Hekate.Server as Server

data Mode = Normal | Short | Clock | Raised | Cancel deriving (Eq,Show,Enum,Bounded)

main :: IO ()
main = do
  forM_ [True,False] interruptedReadiness
  forM_ [minBound..maxBound] run

-- The Ready hook runs after initialization validation and before transport dispatch.
interruptedReadiness :: Bool -> IO ()
interruptedReadiness valid = do
  let fields = textField "mode"
  Right tool <- pure (display "assign" "assign" fields)
  Right req <- pure (readText "assign" fields "go")
  Right svc <- Server.publish November2025 Http 0 tool Nothing (const (pure (Server.Return ["accepted"])))
  sent <- newIORef (0 :: Int)
  retired <- newIORef []
  let open _ frame = do
        modifyIORef' sent (+1)
        Response code hs body <- Server.exchange svc frame
        pure (Incoming code hs (pure (Right (if valid then body else "{}"))) (pure ()))
      cfg = (defaults November2025 Http (pure 0))
        { Client.beforeIssue = \purpose' -> when (purpose' == Ready) (throwIO ThreadKilled) }
  link <- httpSessionConnection November2025 open (pure ()) (\sid -> modifyIORef' retired (sid:))
  outcome <- try @AsyncException $ withClient cfg link $ \client -> do
    supervisor <- newSupervisor client
    _ <- supervise supervisor 10000 RemoteTerms req (const (pure ApproveOnce)) (\_ _ -> pure ())
    pure ()
  Clean <- awaitCompletion (completion link)
  requests <- readIORef sent
  sessions <- readIORef retired
  let interrupted = case outcome of Left ThreadKilled -> True; _ -> False
  unless (interrupted == valid && requests == 1 &&
          sessions == [if valid then Just "prototype-1" else Nothing]) $
    fail (show (outcome, requests, sessions))

run :: Mode -> IO ()
run mode = do
  let fields = textField "mode"
  Right tool <- pure (display "assign" "assign" fields)
  Right req <- pure (readText "assign" fields "go")
  Right svc <- Server.publish November2025 Http 0 tool Nothing (const (pure (Server.Return ["accepted"])))
  retained <- newIORef Nothing
  badClock <- newIORef False
  ready <- newIORef (0::Int)
  sequenceLog <- newIORef ([] :: [(Bool,Int,String)])
  let clock = do
        broken <- readIORef badClock
        when broken (writeIORef badClock False >> fail "injected receipt clock")
        pure 0
      acquire _ f@(Frame _ b) = do
        let requestName | B.isInfixOf "notifications/initialized" b = "ready"
                    | B.isInfixOf "tools/call" b = "call"
                    | B.isInfixOf "tools/list" b = "list"
                    | otherwise = "init"
        index <- (+1) . length . filter (\(opened,_,_) -> opened) <$> readIORef sequenceLog
        let logHead opened = modifyIORef' sequenceLog (++[(opened,index,requestName)])
        logHead True
        n <- if B.isInfixOf "notifications/initialized" b
             then atomicModifyIORef' ready (\i -> (i+1,i+1)) else pure 0
        when (n == 2 || B.isInfixOf "tools/call" b) (Server.expireSession svc)
        Response c h msg <- Server.exchange svc f
        let body = if n /= 2 then pure (Right msg) else do
              unless (c == 404) (fail "expected expired readiness")
              case mode of
                Normal -> pure (Right msg)
                Short -> pure (Left ShortBody)
                Clock -> writeIORef badClock True >> pure (Right msg)
                Raised -> throwIO ThreadKilled
                Cancel -> do
                  -- Arrange a genuine external kill only after entering the second
                  -- 404 read. Wait for the sender before observing the receipts.
                  here <- myThreadId
                  start <- newEmptyMVar
                  done <- newEmptyMVar
                  stalled <- newEmptyMVar
                  _ <- forkFinally (takeMVar start >> killThread here) (putMVar done)
                  (putMVar start () >> takeMVar stalled) `finally` takeMVar done
        pure (Incoming c h body (logHead False))
  retired <- newIORef []
  link <- httpSessionConnection November2025 acquire (pure ()) (\sid -> modifyIORef' retired (sid:))
  ((),Clean) <- withClient (defaults November2025 Http clock) link $ \client -> do
    s <- newSupervisor client
    let ask t = writeIORef retained (Just (retainedWatch t)) >> pure ApproveOnce
    result <- try @SomeException (supervise s 10000 RemoteTerms req ask (\_ _ -> pure ()))
    Just view <- readIORef retained
    Observation _ (History _ phase rows) _ <- observe view
    let trace = [(purpose r,status r,bodyIssue r,recovery r) | r <- rows, purpose r /= List]
    unless (map purpose rows == [List,Invoke,Recover,Ready]) (fail (show rows))
    NotStarted (ReviewFailure ReconnectRequired _ _) <- supervise s 10000 RemoteTerms req ask (\_ _ -> pure ())
    let interrupted = mode `elem` [Raised,Cancel]
        reason | interrupted = Interrupted
               | mode == Clock = ClockFailure
               | otherwise = SessionExpired
        problem = case mode of
          Normal -> Nothing
          Short -> Just IncompleteBody
          _ -> Just reason
        expected = [(Invoke,Just 404,Nothing,Just (RecoveryFailed reason)),
                    (Recover,Just 200,Nothing,Nothing),(Ready,Just 404,problem,Nothing)]
        exitOK = either (\err -> interrupted && fromException err == Just ThreadKilled)
                        (const (not interrupted)) result
    unless (trace == expected && phase == Terminated SessionExpired && exitOK) (fail (show trace))
    actual <- readIORef sequenceLog
    let requests = ["init","ready","list","list","call","init","ready"]
        wanted = [(opened,i,label) | (i,label) <- zip [1..] requests, opened <- [True,False]]
    unless (actual == wanted && all ((==Just Released) . exchangeRelease) rows) (fail (show (actual, rows)))
    print (mode,phase,trace,actual)
  sessions <- readIORef retired
  unless (sessions == [Nothing]) (fail (show sessions))
