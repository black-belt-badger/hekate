{-# LANGUAGE OverloadedStrings #-}
-- A public HTTP adapter checks integer driver statuses. The only difference
-- between Eager and Deferred is which side of the IO return demands the unit.
module Main where

import Control.Concurrent
import Control.DeepSeq (force)
import Control.Exception
import Control.Monad (forM_, unless, when)
import Data.Aeson (Value(Number,String), object, (.=))
import qualified Data.ByteString.Char8 as B
import Data.IORef
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import qualified Hekate.Client as Client
import qualified Hekate.Server as Server
import Hekate.Shape (noArguments)
import System.Timeout (timeout)

data Mode = Success | Eager | Deferred deriving (Eq,Show)
data Scenario = Parent | Child | Stop | Dispose | ExpiredParent | ExpiredChild
              | CancelRead | Handoff | Combined | Exceptional deriving (Eq,Show)
data DriverFailure = DriverFailure String deriving Show
instance Exception DriverFailure
data ClientExit = ClientExit deriving Show
instance Exception ClientExit

decodeStatus :: String -> Int -> ()
decodeStatus _ 0 = ()
decodeStatus stage _ = throw (DriverFailure stage)

main :: IO ()
main = forM_ [November2025,July2026] $ \rev -> do
  let modes = [Success,Eager,Deferred]
      failures = [Eager,Deferred]
      single = [Parent,Stop,Dispose,CancelRead] ++
               if rev==November2025 then [Child,ExpiredParent,ExpiredChild] else [Handoff]
  forM_ single $ \scenario -> forM_ modes $ \mode -> case scenario of
    Stop -> run rev scenario Success mode Success
    Dispose -> run rev scenario Success Success mode
    _ -> run rev scenario mode Success Success
  forM_ [Success,Eager] $ \parent -> forM_ failures $ \stop ->
    forM_ failures (run rev Combined parent stop)
  forM_ modes $ \stop -> forM_ modes (run rev Exceptional Success stop)

run :: Revision -> Scenario -> Mode -> Mode -> Mode -> IO ()
run rev scenario releaseMode stopMode disposeMode = do
  let label = (rev,scenario,releaseMode,stopMode,disposeMode)
      expired = scenario `elem` [ExpiredParent,ExpiredChild]
      child = scenario `elem` [Child,ExpiredChild]
      poisoned = releaseMode/=Success
      repaired = expired && not poisoned
      expectedCleanup = case (stopMode/=Success,disposeMode/=Success) of
        (False,False) -> Clean
        (True,False) -> StopFailed
        (False,True) -> DisposalFailed
        (True,True) -> BothFailed
      expected = if poisoned then Quarantined ReleaseFailed expectedCleanup else expectedCleanup
      expect ok detail = unless ok (fail (show label ++ " " ++ detail))
  events <- newIORef []
  retained <- newIORef Nothing
  badStatus <- newIORef (1::Int)
  readStarted <- newEmptyMVar
  stall <- newEmptyMVar
  let note e = atomicModifyIORef' events (\xs -> (xs ++ [e],()))
      close name mode = do
        note name
        let decode = decodeStatus name <$> readIORef badStatus
        case mode of
          Success -> pure ()
          Eager -> decode >>= evaluate
          Deferred -> decode
  Right def <- pure (display "queue.read" "Read one ticket" noArguments)
  Right req <- pure (readText "queue.read" noArguments ())
  Right svc <- if scenario==Handoff
    then Server.publishInteractive Http 0 def Nothing (\_ () -> note "ask" >> pure (Server.AskAgain "review"))
    else Server.publish rev Http 0 def Nothing (\() -> note "invoke" >> pure (Server.Return ["accepted"]))
  let reply = object ["jsonrpc" .= String "2.0", "id" .= (44::Int), "result" .= object []]
      post _ = do
        note "post"
        let retire = close "child" releaseMode
        if expired then do
          Server.expireSession svc
          pure (ControlPost 404 [] (fail "unexpected 404 entity read") retire)
        else pure (ControlPost 202 [] (pure (Right B.empty)) retire)
      open _ f@(Frame _ raw) = do
        let business = "tools/call" `B.isInfixOf` raw
        when (business && scenario==ExpiredParent) (Server.expireSession svc)
        when ("\"method\":\"initialize\"" `B.isInfixOf` raw) (note "init")
        when ("notifications/initialized" `B.isInfixOf` raw) (note "ready")
        Response code fields bytes <- Server.exchange svc f
        let entity = pure (Right bytes)
            retire = close "parent" (if child then Success else releaseMode)
        pure $ if not business then Incoming code fields entity (pure ())
          else if child then Interactive code fields (\respond -> respond reply >> entity) post retire
          else if scenario==CancelRead then Incoming code fields (putMVar readStarted () >> takeMVar stall) retire
          else Incoming code fields entity retire
  conn <- httpConnection rev open (close "stop" stopMode) (close "dispose" disposeMode)
  let ticket = completion conn
      settings = (standardSettings rev Http) {Client.closeGraceUs=1000000}
  result <- try @ClientExit $ withClient settings conn $ \client -> do
    when (scenario==Exceptional) (throwIO ClientExit)
    manager <- newSupervisor client
    end <- deadlineAfter 5000
    let ask t | generation (offeredChoice t)==0 =
                  writeIORef retained (Just (retainedWatch t)) >> pure ApproveOnce
              | otherwise = pure StopTrying
        invoke = supervise manager end RemoteTerms req ask (\_ _ -> pure ())
    answer <- if scenario/=CancelRead then try @SomeException invoke else do
      done <- newEmptyMVar
      tid <- forkFinally invoke (putMVar done)
      takeMVar readStarted
      throwTo tid UserInterrupt
      takeMVar done
    case answer of
      Left err -> expect (scenario==CancelRead && fromException err==Just UserInterrupt) (displayException err)
      Right _ -> expect (scenario/=CancelRead) "read interruption lost"
    Just view <- readIORef retained
    before@(Observation _ h@(History _ phase rows) disp) <- observe view
    _ <- evaluate (force h)
    [r] <- pure [x | x <- rows, purpose x==Invoke]
    again <- withReviewed client end req (\_ _ -> pure ())
    after <- observe view
    let next = either (\(ReviewFailure why _ _) -> Just why) (const Nothing) again
        valid = case disp of
          Settled (Accepted ["accepted"] _) -> phase==Complete && not expired &&
            scenario `notElem` [CancelRead,Handoff] && not (child && poisoned)
          Settled (Failed why _) -> phase==Terminated why &&
            if expired then why==SessionExpired else
              poisoned && ((scenario==Child && why==ReleaseFailure) ||
                           (scenario==Handoff && why==ReconnectRequired))
          HandedOff 1 -> scenario==Handoff && not poisoned && phase==Terminated Abandoned
          Stopped Interrupted -> scenario==CancelRead && phase==Terminated Interrupted
          _ -> False
        uncertain = expired || scenario==CancelRead || (child && poisoned)
        release bad = Just (if bad then ReleaseFailed else Released)
        control = Control (Number 44) (Just (if expired then 404 else 202))
                  (if expired then Just SessionExpired else Nothing) (release poisoned) True Nothing
                  (if expired then Nothing else Just (Right ()))
        repair | repaired = Just Recovered
               | expired = Just (RecoveryFailed ReleaseFailure)
               | otherwise = Nothing
        purposes = [Discover | rev==July2026] ++ [List,Invoke] ++ if repaired then [Recover,Ready] else []
    expect (before==after && valid && not (pending r) && map purpose rows==purposes &&
            effectEvidence h==(if uncertain then PossiblyIssued else Correlated) &&
            status r==Just (if scenario==ExpiredParent then 404 else 200) &&
            exchangeRelease r==release (poisoned && not child) && controls r==[control | child] &&
            recovery r==repair && next==(if poisoned then Just ReconnectRequired else Nothing))
           (show (h,disp,next))
  case result of
    Left ClientExit -> expect (scenario==Exceptional) "unexpected client exit"
    Right ((),out) -> expect (scenario/=Exceptional && show out==show expected) (show out)
  -- A callback exception leaves no direct cleanup value. The pre-acquired
  -- ticket must still be filled, and it remains readable after the first wait.
  forM_ [1,2::Int] $ \_ -> do
    settled <- timeout 2000000 (awaitCompletion ticket)
    expect (fmap show settled==Just (show expected)) ("ticket " ++ show settled)
  trace <- readIORef events
  let activity | scenario==Exceptional = []
               | otherwise = (if rev==November2025 then ["init","ready"] else []) ++
                   [if scenario==Handoff then "ask" else "invoke" | scenario/=ExpiredParent] ++
                   (if child then ["post","child"] else []) ++ ["parent"] ++
                   (if repaired then ["init","ready"] else [])
  expect (trace==activity ++ ["stop","dispose"]) (show trace)
  print (label,expected,trace)
