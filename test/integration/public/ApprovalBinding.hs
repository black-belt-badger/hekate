{-# LANGUAGE OverloadedStrings #-}
-- A second, public-only probe. No sleep decides the gate order.
module Main where

import Control.Concurrent
import Control.Exception (AsyncException(ThreadKilled), fromException)
import Control.Monad (forM_, unless, when)
import qualified Data.ByteString as B
import Data.IORef
import Data.Text (Text)
import Hekate.Shared
import Hekate.Client hiding (Settings(..), connection)
import qualified Hekate.Server as Server
import Hekate.Shape

check :: String -> Bool -> IO ()
check label condition = unless condition (fail label)

peer :: Revision -> Binding -> IORef Int -> IO (Server.Service, Request [Text])
peer rev via calls = do
  Right def <- pure (display "queue.read" "Read exactly one ticket" noArguments)
  Right service <- Server.publish rev via 0 def Nothing $ \() -> do
    modifyIORef' calls (+1)
    pure (Server.Return ["ticket"])
  Right req <- pure (readText "queue.read" noArguments ())
  pure (service,req)

ignore :: Maybe Execution -> Watch a -> IO ()
ignore _ _ = pure ()

approved :: Turn a -> IO Consent
approved _ = pure ApproveOnce

trial :: Revision -> Binding -> IO ()
trial rev via = do
  count <- newIORef 0
  (service,req) <- peer rev via count
  ctx <- newContext
  tick <- newIORef 0
  changed <- newIORef False
  let cfg = usingContext ctx (defaults rev via (readIORef tick))
  link <- fixture $ \frame -> do
    Response code hs raw <- Server.exchange service frame
    alter <- readIORef changed
    let (a,b) = B.breakSubstring "Read exactly one ticket" raw
    pure (Response code hs (if alter && not (B.null b)
      then a <> "Also update summary" <> B.drop (B.length "Read exactly one ticket") b
      else raw))
  ((),Clean) <- withClient cfg link $ \client -> do
    manager <- newSupervisor client
    let run = supervise manager 5000 RemoteTerms req
        assertCount n = readIORef count >>= check "business during preparation" . (==n)
        verify turn = do
          Just decl <- pure (selectedTool turn)
          check "missing initial offer" (proposal (offeredChoice turn)==Just (advertised decl))
          check "preparation issued business" (effectEvidence (preparationHistory decl)==NotIssued)
          assertCount 0
    Completed _ (Failed Declined _) <- run (\turn -> verify turn >> pure DeclineHere) ignore
    assertCount 0
    changedResult <- run (\turn -> verify turn >> writeIORef changed True >> pure ApproveOnce) ignore
    check "changed declaration issued" $ case changedResult of
      Completed h (Failed OfferChanged (Just _)) -> effectEvidence h==NotIssued
      _ -> False
    writeIORef changed False
    assertCount 0
    Completed _ (Failed ContextChanged _) <- run (\turn -> verify turn >> rotate ctx >> pure ApproveOnce) ignore
    assertCount 0
    Completed _ (Failed Deadline _) <- run (\turn -> verify turn >> writeIORef tick 5000 >> pure ApproveOnce) ignore
    writeIORef tick 0
    assertCount 0
    -- A nested operation using the same supervisor must complete during review.
    Completed _ (Accepted ["ticket"] _) <- run (\turn -> do
      verify turn
      Completed _ (Accepted ["ticket"] _) <- supervise manager 5000 LocalTerms req approved ignore
      pure ApproveOnce) ignore
    assertCount 2
    -- A November re-handshake can replace an otherwise identical catalogue.
    when (rev == November2025 && via == Http) $ do
      answer <- run (\_ -> do
        Server.expireSession service
        Completed _ (Failed SessionExpired _) <- supervise manager 5000 LocalTerms req approved ignore
        pure ApproveOnce) ignore
      check "old pairing reached invocation" $ case answer of
        Completed h (Failed ContextChanged _) -> effectEvidence h == NotIssued
        _ -> False
      assertCount 2
    Right view <- withReviewed client 5000 req $ \decl owner -> do
      (Snapshot _ (Offered choice),view) <- snapshotAndWatch owner
      check "view mismatch" (proposal choice==Just (advertised decl))
      Just work <- authorize owner choice
      Updated <- execute work
      Superseded <- execute work
      pure view
    Observation _ _ (Settled (Accepted ["ticket"] _)) <- observe view
    assertCount 3
  putStrLn ("PASS supervisor-review review " ++ show (rev,via))

cancel :: IO ()
cancel = do
  count <- newIORef 0
  (service,req) <- peer July2026 Stdio count
  started <- newEmptyMVar
  hold <- newEmptyMVar
  once <- newIORef True
  link <- fixture $ \frame@(Frame _ bytes) -> do
    when ("tools/call" `B.isInfixOf` bytes) $ do
      first <- atomicModifyIORef' once (\old -> (False,old))
      when first (putMVar started () >> takeMVar hold)
    Server.exchange service frame
  ((),Clean) <- withClient (defaults July2026 Stdio (pure 0)) link $ \client -> do
    manager <- newSupervisor client
    saved <- newEmptyMVar
    done <- newEmptyMVar
    let run = supervise manager 5000 RemoteTerms req
    tid <- forkFinally (run (\turn -> putMVar saved (retainedWatch turn) >> pure ApproveOnce) ignore) (putMVar done)
    takeMVar started
    view <- takeMVar saved
    killThread tid
    Left err <- takeMVar done
    check "interruption swallowed" (fromException err == Just ThreadKilled)
    Observation _ journal (Stopped Interrupted) <- observe view
    check "lost uncertain evidence" (effectEvidence journal == PossiblyIssued)
    Completed _ (Accepted ["ticket"] _) <- run approved ignore
    readIORef count >>= check "automatic replay" . (==1)
  putStrLn "PASS supervisor-review external cancellation, escaped watch and reusable serial lane"

retirement :: IO ()
retirement = forM_ [False,True] $ \poison -> do
  count <- newIORef 0
  ctx <- newContext
  (service,req) <- peer July2026 Http count
  let acquire _ frame@(Frame _ raw) = do
        Response code hs body <- Server.exchange service frame
        let close = when ("tools/list" `B.isInfixOf` raw) $
              if poison then fail "lost release" else rotate ctx
        pure (Incoming code hs (pure (Right body)) close)
  link <- httpConnection July2026 acquire (pure ()) (pure ())
  let settings = usingContext ctx (defaults July2026 Http (pure 0))
  (out,cleanup) <- withClient settings link $ \client ->
    withReviewed client 5000 req (\_ _ -> fail "invalid preparation reached approval")
  case out of
    Left (ReviewFailure why (Just h) (Just _)) ->
      check "failed preparation history"
        (effectEvidence h==NotIssued && why==(if poison then ReconnectRequired else ContextChanged))
    _ -> fail "missing preparation failure"
  case cleanup of
    Quarantined ReleaseFailed Clean | poison -> pure ()
    Clean | not poison -> pure ()
    _ -> fail "preparation cleanup"
  readIORef count >>= check "preparation side effect" . (==0)
  putStrLn ("PASS supervisor-review preparation release " ++ show poison)

-- End the client scope while a decision is suspended. The saved watch
-- and the top-level result must agree, including for a local refusal.
endpointLoss :: Revision -> Binding -> Consent -> IO ()
endpointLoss rev via decision = do
  calls <- newIORef 0
  (svc,req) <- peer rev via calls
  connection <- fixture (Server.exchange svc)
  entered <- newEmptyMVar
  resume <- newEmptyMVar
  done <- newEmptyMVar
  (view,Clean) <- withClient (defaults rev via (pure 0)) connection $ \client -> do
    manager <- newSupervisor client
    let ask t = putMVar entered (retainedWatch t) >> takeMVar resume >> pure decision
    _ <- forkFinally (supervise manager 10000 RemoteTerms req ask ignore) (putMVar done)
    takeMVar entered
  putMVar resume ()
  Right result <- takeMVar done
  Observation _ h@(History _ (Terminated ClosedScope) []) (Stopped ClosedScope) <- observe view
  check "masked endpoint loss" (result == Halted h ClosedScope && effectEvidence h==NotIssued)
  readIORef calls >>= check "closed endpoint issued" . (==0)
  putStrLn ("PASS supervisor-stop closed " ++ show (rev,via,decision))

-- A second operation may complete while the first prompt is open. Its
-- failed release quarantines the endpoint before the outer decision.
nestedLoss :: Revision -> Consent -> IO ()
nestedLoss rev decision = do
  calls <- newIORef 0
  (svc,req) <- peer rev Http calls
  let acquire _ f@(Frame _ body) = do
        Response code hs msg <- Server.exchange svc f
        let close = when ("tools/call" `B.isInfixOf` body) (fail "nested release")
        pure (Incoming code hs (pure (Right msg)) close)
  link <- httpConnection rev acquire (pure ()) (pure ())
  saved <- newEmptyMVar
  (result,Quarantined ReleaseFailed Clean) <- withClient (defaults rev Http (pure 0)) link $ \client -> do
    manager <- newSupervisor client
    let ask t = do
          putMVar saved (retainedWatch t)
          Completed _ (Accepted ["ticket"] _) <- supervise manager 10000 LocalTerms req approved ignore
          pure decision
    supervise manager 10000 RemoteTerms req ask ignore
  view <- takeMVar saved
  Observation _ h@(History _ (Terminated ReconnectRequired) []) (Stopped ReconnectRequired) <- observe view
  check "masked quarantine" (result == Halted h ReconnectRequired && effectEvidence h==NotIssued)
  readIORef calls >>= check "expected only inner call" . (==1)
  putStrLn ("PASS supervisor-stop quarantined " ++ show (rev,decision))

-- Stopping a still-live interaction must retain the local reason.
localStops :: Revision -> Binding -> IO ()
localStops rev via = do
  calls <- newIORef 0
  (svc,req) <- peer rev via calls
  inCall <- newEmptyMVar
  resume <- newEmptyMVar
  link <- fixture $ \f@(Frame _ body) -> do
    when ("tools/call" `B.isInfixOf` body) (putMVar inCall () >> takeMVar resume)
    Server.exchange svc f
  ((),Clean) <- withClient (defaults rev via (pure 0)) link $ \client -> do
    manager <- newSupervisor client
    let run mode decide = supervise manager 10000 mode req decide ignore
    Halted zero InvalidInput <- run RemoteTerms (const (pure (LimitMicros 0)))
    Halted abandoned Abandoned <- run RemoteTerms (const (pure StopTrying))
    -- A direct operation can occupy the lane outside the shared supervisor.
    done <- newEmptyMVar
    Right () <- withInteraction client 10000 req $ \owner -> do
      Snapshot _ (Offered choice) <- snapshot owner
      Just work <- authorize owner choice
      _ <- forkFinally (execute work) (putMVar done)
      takeMVar inCall
      let decide t = pure (if priorAttempt t == Just Contended then StopTrying else ApproveOnce)
      Halted busy Busy <- run LocalTerms decide
      check "local stop issued" (all ((==NotIssued) . effectEvidence) [zero,abandoned,busy])
      putMVar resume ()
      Right Updated <- takeMVar done
      pure ()
    pure ()
  readIORef calls >>= check "local stop replayed" . (==1)
  putStrLn ("PASS supervisor-stop local " ++ show (rev,via))

main :: IO ()
main = do
  forM_ [November2025,July2026] $ \rev -> forM_ [Stdio,Http] (trial rev)
  cancel
  retirement
  forM_ [November2025,July2026] $ \rev -> do
    forM_ [Stdio,Http] $ \via -> do
      localStops rev via
      forM_ [ApproveOnce,DeclineHere] (endpointLoss rev via)
    forM_ [ApproveOnce,DeclineHere] (nestedLoss rev)
