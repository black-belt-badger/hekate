{-# LANGUAGE OverloadedStrings, RankNTypes #-}
-- Imports only the advertised application modules and examples, no scheduler internals.
module Main where

import qualified Author
import Consumer
import Control.Concurrent
import Control.Exception (AsyncException(..),try)
import Control.Monad (unless,when,replicateM_,forM_)
import Data.Aeson (Value(..),decodeStrict',encode,object,(.=),toJSON)
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Lazy as L
import Data.IORef
import qualified Data.Text as T
import Hekate.Client.Engine
import Scope (cleanScope)
import Hekate.Contract
import qualified Hekate.Server.Engine as S

observe :: String -> Bool -> IO ()
observe label ok = unless ok (fail label) >> putStrLn ("PASS " ++ label)

rows :: History -> [Receipt]
rows (History _ _ rs) = rs

method :: Frame -> Value
method (Frame _ raw) = case decodeStrict' raw of
  Just (Object v) -> maybe Null id (K.lookup "method" v)
  _ -> Null

modify :: (Value -> Value) -> Response -> Response
modify f (Response code hs body) = case decodeStrict' body of
  Just v -> Response code hs (L.toStrict (encode (f v)))
  Nothing -> Response code hs body

result :: (K.KeyMap Value -> K.KeyMap Value) -> Value -> Value
result f (Object obj) | Just (Object v) <- K.lookup "result" obj =
  Object (K.insert "result" (Object (f v)) obj)
result _ v = v

using :: Settings -> Exchange -> (forall s. Client s -> IO a) -> IO a
using cfg f use = fixture f >>= \link -> cleanScope cfg link use

-- This simulated multi-page peer owns its cursor. Ask the single-page
-- author for the underlying catalogue only after consuming that parameter.
catalogue :: Frame -> Frame
catalogue frame@(Frame hs raw) = case decodeStrict' raw of
  Just (Object req) | Just (Object p) <- K.lookup "params" req,
                      Just (String "second") <- K.lookup "cursor" p ->
    Frame hs (L.toStrict (encode (Object (K.insert "params" (Object (K.delete "cursor" p)) req))))
  _ -> frame

main :: IO ()
main = do
  Right spec <- pure quote
  Right three <- pure (portable 3)
  let inputFor area = Basket area three
      cfg = defaults July2026 Http (pure 0)
      isCall f = method f == String "tools/call"
      once config f = fixture f >>= \link -> fst <$> callOnce config link 100 spec pln (inputFor "north")
      ok (Finished _ (Accepted 750 _)) = True
      ok _ = False
  effects <- newIORef 0
  serverA <- Author.service July2026 Http 10 "Region" effects
  let peer = S.exchange serverA
  -- This is a regular, live exchange. No clock failure or cancellation.
  started <- newEmptyMVar
  release <- newEmptyMVar
  let inFlight f = do
        answer <- peer f
        when (isCall f) (putMVar started () >> takeMVar release)
        pure answer
  using cfg inFlight $ \c -> do
    run <- newRun c
    done <- newEmptyMVar
    _ <- forkIO (invoke run 100 spec pln (inputFor "north") >>= putMVar done . finish)
    takeMVar started
    live <- history run
    actual <- readIORef effects
    putMVar release ()
    settled <- takeMVar done
    observed <- history run
    print ("during valid exchange"::String,actual,effectEvidence live,effectEvidence observed)
    observe "live history reports pending issuance while the adapter holds a completed response"
      (actual == 1 && effectEvidence live == PossiblyIssued && pending (last (rows live)) && ok settled && effectEvidence observed == Correlated)
  writeIORef effects 0
  -- Four independent positive controls for additional mutations.
  let transformOn target change f = do
        response <- peer f
        pure (if method f == String target then modify change response else response)
      replaceId (Object obj) = Object (K.insert "id" (Number 999) obj)
      replaceId v = v
      rejects expected (Finished _ (Failed actual _)) = actual == expected
      rejects _ _ = False
  once cfg (transformOn "tools/call" replaceId) >>= observe "control rejects mismatched reply ID" . rejects Uncorrelated
  once cfg (transformOn "tools/call" (result (K.delete "content"))) >>= observe "control rejects missing content" . rejects BadContent
  once cfg (transformOn "tools/list" (result (K.delete "cacheScope"))) >>= observe "control rejects missing list scope" . rejects BadPage
  forM_ ["server/discover","tools/list"] $ \m ->
    once cfg (transformOn m (result (K.insert "cacheScope" (String "public")))) >>=
      observe ("public cache at " ++ T.unpack m) . ok
  let charged f = do
        Response code hs b <- peer f
        pure (Response code (("X-Example",T.replicate 2048 "x"):hs) b)
      limited = cfg {byteLimit=2048}
      longInput config = do
        con <- fixture peer
        fst <$> callOnce config con 100 spec pln (inputFor (T.replicate 1300 "a"))
  once cfg charged >>= observe "header charge control" . ok
  incoming <- once limited charged
  observe "charge incoming headers" (case incoming of
    Finished h (Failed Budget _) -> map purpose (rows h)==[Discover]
    _ -> False)
  longInput cfg >>= observe "long mirrored value control" . ok
  outgoing <- longInput limited
  observe "charge outbound mirrors before invocation" (case outgoing of
    Finished h (Failed Budget _) -> map purpose (rows h)==[Discover,List]
    _ -> False)
  forM_ (zip ["server/discover","tools/list","tools/call"] [1..]) $ \(target,n) -> do
    trial <- once cfg (transformOn target (result (K.delete "resultType")))
    observe ("omitted resultType defaults to complete at "++T.unpack target) (ok trial)
    invalid <- once cfg (transformOn target (result (K.insert "resultType" Null)))
    observe ("reject null resultType at "++T.unpack target) (case invalid of
      Finished h (Failed InvalidEnvelope _) -> map purpose (rows h)==take n [Discover,List,Invoke]
      _ -> False)
  forM_ [False,True] $ \refusal -> forM_ [-0.01,0,1,1.01] $ \priority -> do
    let block = object ["type".=String "text","text".=String "value",
                        "annotations".=object ["priority".=Number priority]]
        content = result (K.insert "content" (toJSON [block]) . K.insert "isError" (Bool refusal))
    trial <- once cfg (transformOn "tools/call" content)
    observe ("priority "++show (refusal,priority))
      (if priority < 0 || priority > 1 then rejects BadContent trial
       else if refusal then case trial of Finished _ Refused{} -> True; _ -> False
       else ok trial)
  let ask = result (const (K.fromList [("resultType",String "input_required"),("requestState",String "again")]))
  using (cfg {maxAttempts=32}) (transformOn "tools/call" ask) $ \c -> do
    Waiting _ one <- start c 100 "north"
    Waiting _ two <- resume one True
    Waiting _ threeMore <- resume two True
    final <- resume threeMore True
    observe "third follow-up closes interaction" (case final of
      Done h (Failed BadInteraction _) -> map purpose (rows h)==[Discover,List,Invoke,List,FollowUp,List,FollowUp,List,FollowUp]
      _ -> False)
  fractional <- newIORef 0
  let fractionalClock = cfg {now=readIORef fractional,beforeIssue= \why -> when (why==Invoke) (writeIORef fractional 1)}
      withTTL n = transformOn "tools/list" (result (K.insert "ttlMs" (Number n)))
  once fractionalClock (withTTL 0.5) >>= observe "submillisecond TTL never becomes zero policy" . rejects Stale
  writeIORef fractional 0
  once fractionalClock (withTTL 1.5) >>= observe "positive fractional remainder admits call" . ok
  time <- newIORef 0
  let afterDeadline f = do
        response <- peer f
        when (isCall f) (writeIORef time 101)
        pure response
  once (cfg {now=readIORef time}) afterDeadline >>= observe "control rejects strictly late receipt" . rejects Late
  writeIORef effects 0
  -- Pause exactly after the effect and receipt of the response by the adapter.
  flag <- newIORef False
  blocked <- newEmptyMVar
  stall <- newEmptyMVar
  let clock = do
        pause <- atomicModifyIORef' flag (\p -> (False,p))
        when pause (putMVar blocked () >> takeMVar stall)
        pure 0
      afterReturn f = do
        r <- peer f
        when (isCall f) (writeIORef flag True)
        pure r
      stopAtClock action = do
        outcome <- newEmptyMVar
        child <- forkIO (try (action >> pure ()) >>= putMVar outcome)
        takeMVar blocked
        killThread child
        answer <- takeMVar outcome
        observe "worker interrupted after exchange returned" (answer == Left ThreadKilled)
  using (cfg {now=clock}) afterReturn $ \c -> do
    run <- newRun c
    stopAtClock (invoke run 100 spec pln (inputFor "north"))
    h <- history run
    hits <- readIORef effects
    print (hits,effectEvidence h,map purpose (rows h))
    observe "interruption at receipt preserves uncertain evidence and retires the pending row"
      (hits == 1 && effectEvidence h == PossiblyIssued && map purpose (rows h) == [Discover,List,Invoke] &&
       cause (last (rows h)) == Just Interrupted && not (pending (last (rows h))))
  sent <- newIORef (0::Int)
  writeIORef effects 0
  let resumed f = do
        r <- peer f
        when (isCall f) $ do
          n <- atomicModifyIORef' sent (\i -> (i+1,i+1))
          when (n == 2) (writeIORef flag True)
        pure r
  using (cfg {now=clock}) resumed $ \c -> do
    run <- newRun c
    Waiting _ k <- invoke run 100 spec pln (inputFor "wait")
    stopAtClock (resume k True)
    h <- history run
    again <- finish <$> resume k True
    frames <- readIORef sent
    hits <- readIORef effects
    print (map purpose (rows h),frames,hits)
    observe "a spent continuation cannot send twice after interruption"
      (frames == 2 && hits == 1 && elem FollowUp (map purpose (rows h)) &&
       case again of Finished _ (Failed AlreadyUsed _) -> True; _ -> False)
  writeIORef effects 0
  ticks <- newIORef 0
  armed <- newIORef False
  let cfgDelayed = cfg {now=readIORef ticks,beforeIssue= \why -> when (why==Invoke) (writeIORef armed True),
                        context=probeContext $ do
                          active <- readIORef armed
                          when active (writeIORef ticks 101)
                          pure 0}
  late <- once cfgDelayed peer
  hitsLate <- readIORef effects
  observe "context lookup crossing cutoff prevents dispatch"
    (hitsLate == 0 && case late of Finished h (Failed Deadline _) -> effectEvidence h == NotIssued; _ -> False)
  listing <- newIORef (0 :: Int)
  let unavailable f | method f == String "tools/list" = do
                        count <- atomicModifyIORef' listing (\n -> (n+1,n+1))
                        if count == 1 then peer f else fail "listing unavailable"
                    | otherwise = peer f
  using cfg unavailable $ \c -> do
    run <- newRun c
    Waiting _ k <- invoke run 100 spec pln (inputFor "wait")
    replicateM_ 20 (resume k True)
    h <- history run
    print (length (rows h),length (filter ((==List) . purpose) (rows h)))
    observe "twenty failed preflight retries exhaust one bounded ledger"
      (length (rows h) == maxAttempts cfg - 1 && case h of History _ (Terminated _) _ -> True; _ -> False)
  let cursor (Frame _ raw) = case decodeStrict' raw of
        Just (Object req) | Just (Object params) <- K.lookup "params" req -> K.lookup "cursor" params
        _ -> Nothing
      pageWith empty r = modify (result (K.insert "nextCursor" (String "second") .
                            (if empty then K.insert "tools" (toJSON ([]::[Value])) else id))) r
      paginated empty cyclePage f = do
        answer <- peer (catalogue f)
        pure (if method f == String "tools/list" && (cyclePage || cursor f == Nothing)
              then pageWith empty answer else answer)
  page <- once cfg (paginated True False)
  observe "opaque cursor finds a second-page match" (ok page)
  duplicate <- once cfg (paginated False False)
  observe "conflicting second page fails before dispatch" (case duplicate of
    Finished h (Failed Ambiguous _) -> effectEvidence h == NotIssued; _ -> False)
  loop <- once cfg (paginated True True)
  observe "repeated cursor is bounded" (case loop of Finished _ (Failed CursorCycle _) -> True; _ -> False)
  capped <- once (cfg {maxPages=1}) (paginated True False)
  observe "page limit is distinct from missing tool" (case capped of Finished _ (Failed PageLimit _) -> True; _ -> False)
  let wrongBlock f = do
        r <- peer f
        pure (if isCall f then modify (result (K.insert "content" (toJSON [Null]))) r else r)
      noCache f = do
        r <- peer f
        pure (if method f == String "server/discover" then modify (result (K.delete "ttlMs" . K.delete "cacheScope")) r else r)
  once cfg wrongBlock >>= observe "reject null content block" . rejects BadContent
  once cfg noCache >>= observe "reject incomplete discovery" . rejects BadDiscovery
  serverB <- Author.service July2026 Http 10 "Area" effects
  switched <- newIORef False
  let malformed f = do
        second <- readIORef switched
        if not second && isCall f then do
          writeIORef switched True
          let Frame _ raw = f
          case decodeStrict' raw of
            Just (Object req) -> pure (Response 400 [] (L.toStrict (encode (object
              ["jsonrpc" .= String "2.0","id" .= K.lookup "id" req,
               "error" .= object ["code" .= (-32020::Int)]]))))
            _ -> fail "expected request"
        else S.exchange (if second then serverB else serverA) f
  repaired <- once cfg malformed
  observe "malformed error cannot authorize re-invocation"
    (case repaired of Finished h (Failed InvalidEnvelope _) -> map purpose (rows h) == [Discover,List,Invoke]; _ -> False)
  -- Change the epoch immediately after the continuation's first validation.
  epochReads <- newIORef (0 :: Int)
  resuming <- newIORef False
  let changing = do
        active <- readIORef resuming
        if not active then pure 0 else
          atomicModifyIORef' epochReads (\n -> (n+1, if n==0 then 0 else 1))
  writeIORef effects 0
  using (cfg {context=probeContext changing}) peer $ \c -> do
    run <- newRun c
    Waiting _ k <- invoke run 100 spec pln (inputFor "wait")
    writeIORef resuming True
    resumedRound <- finish <$> resume k True
    count <- readIORef effects
    readsMade <- readIORef epochReads
    print ("epoch reads during resume"::String,readsMade,count)
    observe "epoch change during re-listing prevents follow-up"
      (readsMade >= 2 && count == 0 && case resumedRound of Finished _ (Failed ContextChanged _) -> True; _ -> False)
  writeIORef effects 0
  using cfg peer $ \c -> do
    run <- newRun c
    round1@(Waiting _ k) <- invoke run 100 spec pln (inputFor "wait")
    case finish round1 of
      NeedsInput _ -> pure ()
      _ -> fail "expected input-required observation"
    resumedRound <- finish <$> resume k True
    count <- readIORef effects
    observe "NeedsInput is only a view and does not revoke a continuation"
      (count == 1 && ok resumedRound)

  using cfg peer $ \c -> do
    run <- newRun c
    Waiting _ k <- invoke run 100 spec pln (inputFor "wait")
    declined <- finish <$> resume k False
    again <- finish <$> resume k True
    observe "decline revokes every alias" (case (declined,again) of
      (Finished _ (Failed Declined _),Finished _ (Failed AlreadyUsed _)) -> True; _ -> False)
  legacy <- Author.service November2025 Http 0 "Unused" effects
  holdInit <- newEmptyMVar
  hello <- newEmptyMVar
  nHello <- newIORef (0::Int)
  let slowInit f = do
        when (method f == String "initialize") $ do
          modifyIORef' nHello (+1)
          putMVar hello ()
          takeMVar holdInit
        S.exchange legacy f
      old = defaults November2025 Http (pure 0)
  link <- fixture slowInit
  cleanScope old link $ \c -> do
    completed <- newEmptyMVar
    _ <- forkIO (start c 3000 "north" >>= putMVar completed . finish)
    takeMVar hello
    other <- finish <$> start c 3000 "north"
    putMVar holdInit ()
    first <- takeMVar completed
    later <- finish <$> start c 3000 "north"
    handshakes <- readIORef nHello
    observe "one connection owner serializes the whole handshake before session mutation"
      (ok first && ok later && handshakes == 1 && case other of Finished _ (Failed Busy _) -> True; _ -> False)
  reused <- try (cleanScope old link (\_ -> pure ())) :: IO (Either IOError ())
  observe "a connection cannot be reacquired with a fresh ID allocator" (case reused of Left _ -> True; _ -> False)
  let stalled _ = threadDelay 2000000 >> fail "late"
  timed <- once cfg stalled
  observe "silent adapter times out and releases its owner" (case timed of Finished _ (Failed Deadline _) -> True; _ -> False)

  managed <- newContext
  writeIORef effects 0
  let changeBefore purpose' = when (purpose' == Invoke) (rotate managed)
  changed <- once (cfg {context=managed,beforeIssue=changeBefore}) peer
  hitsChanged <- readIORef effects
  observe "managed context rotation prevents stale issuance" (hitsChanged == 0 && rejects ContextChanged changed)
  writeIORef armed False
  writeIORef ticks 0
  let staleCfg = cfgDelayed {context=probeContext $ do
        active <- readIORef armed
        when active (writeIORef ticks 10)
        pure 0}
  stale <- once staleCfg peer
  hitsStale <- readIORef effects
  observe "context lookup crossing only TTL prevents dispatch" (hitsStale == 0 && rejects Stale stale)
  let badClock = do
        pause <- readIORef flag
        if pause then fail "clock unavailable" else pure 0
  using (cfg {now=badClock}) afterReturn $ \c -> do
    run <- newRun c
    outcome <- try (invoke run 100 spec pln (inputFor "north") >> pure ()) :: IO (Either IOError ())
    h <- history run
    observe "receipt clock exceptions preserve issuance" (case outcome of
      Left _ -> effectEvidence h == PossiblyIssued && not (pending (last (rows h)))
      _ -> False)
  let loss f | isCall f = peer f >> fail "lost after execution"
             | otherwise = peer f
  writeIORef effects 0
  lost <- once cfg loss
  hitsLost <- readIORef effects
  observe "transport loss never authorizes replay" (hitsLost == 1 && rejects TransportLost lost)
