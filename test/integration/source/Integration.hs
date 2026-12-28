{-# LANGUAGE OverloadedStrings, RankNTypes #-}
module Main where

import qualified Author
import Consumer
import Control.Concurrent
import Control.Exception (AsyncException(..),try)
import Control.Monad (unless,when,replicateM)
import Data.Aeson (Value(..),object,(.=),decodeStrict')
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Data.IORef
import Data.Text (Text)
import Data.Text.Encoding (decodeUtf8)
import System.Environment (getArgs)
import Hekate.Client.Engine
import Scope (cleanScope)
import Hekate.Contract
import Hekate.Mirrors (compilePlan)
import qualified Hekate.Client.Runtime as R
import qualified Hekate.Server.Engine as S
import Hekate.Wire (bytes,get,header,field)
import qualified Transitions
import qualified Table
import qualified Writer

check :: String -> Bool -> IO ()
check label ok = unless ok (fail label) >> putStrLn ("PASS " ++ label)

rows :: History -> [Receipt]
rows (History _ _ rs) = rs

failed :: Cause -> Evidence -> Once a -> Bool
failed why ev (Finished h (Failed msg _)) = msg == why && effectEvidence h == ev
failed _ _ _ = False

success :: Once Integer -> Bool
success (Finished h (Accepted 750 _)) = effectEvidence h == Correlated
success _ = False

method :: Frame -> Maybe Text
method (Frame _ body) = decodeStrict' body >>= get "method"

using :: Settings -> Exchange -> (forall s. Client s -> IO a) -> IO a
using cfg f use = fixture f >>= \link -> cleanScope cfg link use

main :: IO ()
main = do
  [trace] <- getArgs
  B.writeFile trace B.empty
  let capture label link frame@(Frame hs raw) = do
        let logLine x = B.appendFile trace (bytes x <> "\n")
        logLine (object ["case" .= (label::Text),"headers" .= hs,"request" .= decodeUtf8 raw])
        r@(Response code extras body) <- link frame
        logLine (object ["case" .= label,"status" .= code,"headers" .= extras,"reply" .= decodeUtf8 body])
        pure r
      count ref expected label = readIORef ref >>= check label . (== (expected::Int))
      via cfg link area = using cfg link (\c -> finish <$> start c 100 area)
      cfg0 = defaults July2026 Http (pure 0)
      cfgOld = defaults November2025 Http (pure 0)
  t <- either (fail . show) pure quote
  n <- either (fail . show) pure (portable 3)
  effects <- newIORef 0
  serverA <- Author.service July2026 Http 10 "Region" effects
  serverB <- Author.service July2026 Http 10 "Area" effects
  let a = S.exchange serverA
      b = S.exchange serverB
  seen <- newIORef []
  let spy frame = modifyIORef' seen (frame:) >> a frame
  link <- fixture (capture "ordinary" spy)
  (basic,Clean) <- callOnce cfg0 link 100 t pln (Basket "north" n)
  frames <- reverse <$> readIORef seen
  check "one public call traverses discovery, list, issue, dispatch, refinement" (success basic &&
    map method frames == map Just ["server/discover","tools/list","tools/call"] &&
    case last frames of Frame hs _ -> header "Mcp-Param-Region" hs == Just "north")
  count effects 1 "exactly one business effect"
  writeIORef effects 0
  changed <- via cfg0 (capture "currency" a) "wrong-unit"
  check "USD fails domain refinement after a correlated response" (failed (Domain "unexpected currency") Correlated changed)
  count effects 1 "currency failure never repeats the call"
  writeIORef effects 0
  let loseList f | method f == Just "tools/list" = pure (Response 500 [] B.empty)
                 | otherwise = a f
  noList <- via cfg0 (capture "lost-list" loseList) "north"
  check "lost discovery does not imply application delivery" (failed Uncorrelated NotIssued noList)
  count effects 0 "list failure leaves handler untouched"
  let wrongShape f | method f == Just "tools/list" = do
                       Response code hs body <- a f
                       let changedName = C.pack (swapName (C.unpack body))
                           swapName [] = []
                           swapName xs@(x:rest) | take 7 xs == "\"cents\"" = "\"other\"" ++ swapName (drop 7 xs)
                                       | otherwise = x : swapName rest
                       pure (Response code hs changedName)
                   | otherwise = a f
  conflict <- via cfg0 (capture "shape" wrongShape) "north"
  check "incompatible declaration refused before dispatch"
    (failed SchemaMismatch NotIssued conflict)
  count effects 0 "known shape mismatch has no effect"
  let hidden = object ["type" .= String "object","additionalProperties" .=
                     object ["type" .= String "string","x-mcp-header" .= String "Region"]]
  check "unsupported nested annotation cannot become an empty plan"
    (case compilePlan hidden of Left _ -> True; _ -> False)
  tick <- newIORef 0
  auth <- newIORef 1
  let pause action cfg = cfg { now = readIORef tick,context = probeContext (readIORef auth),
                              beforeIssue = \why -> when (why == Invoke) action }
  expired <- via (pause (writeIORef tick 10) cfg0) (capture "expired-plan" a) "north"
  check "queued plan expires between receipt and issue" (failed Stale NotIssued expired)
  writeIORef tick 0
  rotated <- via (pause (modifyIORef' auth (+1)) cfg0) (capture "rotated" a) "north"
  check "context changes invalidate identical definitions" (failed ContextChanged NotIssued rotated)
  delayed <- via (pause (writeIORef tick 100) cfg0) (capture "deadline" a) "north"
  check "deadline equality blocks issuance without a timer" (failed Deadline NotIssued delayed)
  count effects 0 "no stale or expired work executed"
  writeIORef tick 0
  let late f = do
        r <- a f
        when (method f == Just "tools/call") (writeIORef tick 100)
        pure r
  missed <- via (cfg0 {now=readIORef tick}) (capture "late" late) "north"
  check "complete frame at cutoff is late" (failed Late PossiblyIssued missed)
  count effects 1 "late response left one real effect"
  let blocks = [object ["type" .= String "text","text" .= String "try another quantity"],
                object ["type" .= String "text","text" .= String "limit is ten"]]
      display refusal f@(Frame _ request) = case method f of
        Just "server/discover" -> a f
        m -> do
          let resultFields = if m == Just "tools/list" then
                         ["tools" .= [object ["name" .= String "display",
                          "inputSchema" .= schema (input t)]],"ttlMs" .= (0::Int),"cacheScope" .= String "private"]
                       else ["content" .= blocks,"isError" .= refusal,
                             "_meta" .= object ["vendor.example/id" .= String "abc"]]
          pure (Response 200 [] (bytes (object ["jsonrpc" .= String "2.0",
            "id" .= (decodeStrict' request >>= field "id"),
            "result" .= object (("resultType" .= String "complete"):resultFields)])))
      displayRun refusal = using cfg0 (capture "display" (display refusal)) $ \c -> do
        run <- newRun c
        finish <$> invokeContent run 100 "display" (input t) (Basket "north" n)
  displayOK <- displayRun False
  displayError <- displayRun True
  check "content-only result retains omission and both blocks"
    (case displayOK of Finished _ (Accepted bs raw) -> bs == [TextBlock "try another quantity",TextBlock "limit is ten"] && field "structuredContent" raw == Nothing; _ -> False)
  check "rich refusal retains blocks and metadata"
    (case displayError of
       Finished _ (Refused raw) -> get "content" raw == Just blocks &&
         (field "_meta" raw >>= field "vendor.example/id") == Just (String "abc")
       _ -> False)
  let changedPlan f = if method f == Just "tools/call" then b f else a f
  mismatch <- via cfg0 (capture "mismatch" changedPlan) "north"
  check "header mismatch preserves the original error without automatic replay" (case mismatch of
    Finished h (Failed (PeerError (-32020) _) (Just raw)) ->
      get "code" raw == Just (-32020::Int) && map purpose (rows h) == [Discover,List,Invoke]
    _ -> False)
  count effects 1 "header mismatch did not execute a second invocation"
  writeIORef effects 0
  legacy <- Author.service November2025 Http 0 "Unused" effects
  using cfgOld (capture "session" (S.exchange legacy)) $ \c -> do
    initial <- finish <$> start c 100 "north"
    S.expireSession legacy
    missing <- finish <$> start c 100 "north"
    again <- finish <$> start c 100 "north"
    check "November session 404 reinitializes once without replay"
      (success initial && success again && case missing of
        Finished h (Failed SessionExpired _) ->
          map purpose (rows h) == [List,Recover,Ready] && effectEvidence h == NotIssued
        _ -> False)
  count effects 2 "two legacy calls ran across three operations"
  let expireOnIssue f = do
        when (method f == Just "tools/call") (S.expireSession legacy)
        S.exchange legacy f
  S.expireSession legacy
  lostSession <- via cfgOld (capture "session-at-issue" expireOnIssue) "north"
  check "expired November session during invocation preserves uncertain receipt"
    (case lostSession of
       Finished h (Failed SessionExpired _) ->
         map purpose (rows h) == [Handshake,Ready,List,Invoke,Recover,Ready] &&
         effectEvidence h == PossiblyIssued
       _ -> False)
  count effects 2 "no replay after November reinitialization"
  let unknownMethod f | method f == Just "tools/call" = pure (Response 404 [] B.empty)
                      | otherwise = a f
  gone <- via cfg0 (capture "july-404" unknownMethod) "north"
  check "July 404 cannot open a November session" (case gone of
    Finished h (Failed _ _) -> map purpose (rows h) == [Discover,List,Invoke]
    _ -> False)
  writeIORef effects 0
  abandoned <- via cfg0 (capture "abandon" a) "wait"
  check "state-only one-shot result reports NeedsInput with a receipt"
    (case abandoned of NeedsInput h -> effectEvidence h == Correlated; _ -> False)
  using cfg0 (capture "resume" a) $ \c -> do
    Waiting first k <- start c 100 "wait"
    invalid <- finish <$> resume k (error "deferred decision")
    check "failed validation leaves resume permit usable"
      (case invalid of Finished _ (Failed _ _) -> True; _ -> False)
    startGate <- newEmptyMVar
    winners <- newEmptyMVar
    _ <- replicateM 24 (forkIO (readMVar startGate >> resume k True >>= putMVar winners . finish))
    putMVar startGate ()
    answers <- replicateM 24 (takeMVar winners)
    check "24 observers, one distinct follow-up request and receipt"
      (case filter success answers of
        [Finished h _] -> map purpose (rows h) == [Discover,List,Invoke,List,FollowUp] &&
          requestId (last (rows h)) /= requestId (last (rows first))
        _ -> False)
  count effects 1 "one resumed business effect"
  -- Stop between validation and issue. No dispatch means the permit can be reused.
  blockResume <- newIORef True
  let gateCfg = cfg0 { context = probeContext (readIORef auth), beforeIssue = \why -> do
        stall <- readIORef blockResume
        when (why == FollowUp && stall) (writeIORef blockResume False >> fail "synthetic gate interruption") }
  using gateCfg (capture "unsent-resume" a) $ \c -> do
    Waiting _ k <- start c 100 "wait"
    failure <- try (resume k True)
    resumed <- resume k True
    check "pre-issue exception leaves follow-up usable"
      (case failure of Left (_::IOError) -> success (finish resumed); _ -> False)
  using (cfg0 {context = probeContext (readIORef auth)}) (capture "epoch-resume" a) $ \c -> do
    Waiting _ k <- start c 100 "wait"
    modifyIORef' auth (+1)
    denied <- finish <$> resume k True
    check "prior workflow cannot cross context epoch"
      (case denied of Finished _ (Failed ContextChanged _) -> True; _ -> False)
  ready <- newEmptyMVar
  hold <- newEmptyMVar
  let blocked f | method f == Just "tools/call" = putMVar ready () >> takeMVar hold >> a f
                | otherwise = a f
  using cfg0 blocked $ \c -> do
    run <- newRun c
    done <- newEmptyMVar
    worker <- forkIO (try (invoke run 100 t pln (Basket "north" n)) >>= putMVar done)
    takeMVar ready
    charged <- inUse c
    busy <- finish <$> start c 100 "north"
    check "stalled writer reserves bytes and bounds admission"
      (charged > 0 && charged <= byteLimit cfg0 && failed Busy NotIssued busy)
    killThread worker
    interrupted <- takeMVar done
    h <- history run
    remaining <- inUse c
    check "typed supervisor interruption escapes with receipt and no capacity leak"
      (case interrupted of Left ThreadKilled -> remaining == 0 && effectEvidence h == PossiblyIssued; _ -> False)
    putMVar hold ()
    healthy <- finish <$> start c 100 "north"
    check "healthy request after interrupted synthetic exchange" (success healthy)
  later <- using cfg0 a (\c -> pure (finish <$> start c 100 "north"))
  after <- later
  check "escaped action after close cannot issue" (failed ClosedScope NotIssued after)
  let live = R.step 0 10
      path = foldl (\(s,es) e -> let (v,more) = live s e in (v,es ++ more)) (R.Queued,[])
  check "late correlated reply suppresses deferred cancellation"
    (path [R.Claim,R.Issue,R.Cancel,R.Reply,R.Written] == (R.Stopped,[R.BeginWrite,R.Wake PossiblyIssued]))
  check "late frame cannot win before a delayed timer"
    (R.step 11 10 R.Sent R.Reply == (R.Stopped,[R.Wake PossiblyIssued]))
  check "subscription acknowledgment and idempotent terminal alternatives"
    (R.observe R.Opening R.Update == (R.Opening,False) &&
     R.observe R.Active R.Graceful == (R.Completed,True) &&
     R.observe R.Completed R.PeerCancelled == (R.Completed,False) &&
     R.observe R.Active R.PeerCancelled == (R.Cancelled,True) &&
     R.observe R.Cancelled R.Graceful == (R.Cancelled,False))
  Writer.exercise capture
  Transitions.checks
  Table.verify
