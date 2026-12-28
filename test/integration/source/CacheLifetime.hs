{-# LANGUAGE OverloadedStrings #-}
-- Consumer only. No imports of the model's scheduler, wire helpers or test suite.
module Main where

import qualified Author
import Consumer
import Control.Concurrent
import Control.Exception (try,AsyncException(..),finally)
import Control.Monad (unless,when,forM_)
import Data.Aeson (Value(..),decodeStrict',encode,object,(.=))
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.IORef
import qualified Data.Text as T
import GHC.Conc (ThreadStatus(..),threadStatus)
import System.IO (hClose,hFlush,Handle)
import System.Posix.IO (createPipe,fdToHandle)
import System.Timeout (timeout)
import Hekate.Client.Engine
import Scope (cleanScope)
import Hekate.Contract (Revision(..),portable)
import qualified Hekate.Contract as Contract
import qualified Hekate.Server.Engine as S
import qualified Hekate.Server.Stdio as D

observe :: String -> Bool -> IO ()
observe label ok = unless ok (fail label) >> putStrLn ("PASS " ++ label)

body :: Frame -> Value
body (Frame _ b) = maybe Null id (decodeStrict' b)
field :: K.Key -> Value -> Maybe Value
field k (Object o) = K.lookup k o
field _ _ = Nothing
method :: Frame -> Maybe Value
method = field "method" . body
is :: T.Text -> Frame -> Bool
is key frame = method frame == Just (String key)
accepted :: Once Integer -> Bool
accepted (Finished _ (Accepted 750 _)) = True
accepted _ = False
pipe :: IO (Handle,Handle)
pipe = do
  (x,y) <- createPipe
  (,) <$> fdToHandle x <*> fdToHandle y
waitBlocked :: ThreadId -> IO ()
waitBlocked tid = do
  state <- threadStatus tid
  case state of
    ThreadBlocked _ -> pure ()
    ThreadRunning -> threadDelay 1000 >> waitBlocked tid
    _ -> fail (show state)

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
  Right t <- pure quote
  Right n <- pure (portable 3)
  let dates = [November2025,July2026]
      bindings = [Stdio,Http]
      cfg = defaults July2026 Http (pure 0)
      old = defaults November2025 Http (pure 0)
      runOnce c link = fst <$> callOnce c link 3000 t pln (Basket "north" n)
      runOn c f = fixture f >>= runOnce c
  effects <- newIORef 0
  service <- Author.service July2026 Http 100 "Region" effects
  let peer = S.exchange service
  control <- runOn cfg peer
  hits <- readIORef effects
  observe "control successful one-shot returned 750 with one effect" (accepted control && hits == 1)
  writeIORef effects 0
  let closingLink f = connection July2026 Http (const f) (pure ()) (fail "retirement failed")
      lost frame = if is "tools/call" frame then fail "lost" else peer frame
      onceWith f q = do
        link <- closingLink f
        callOnce cfg link 3000 t pln (Basket "north" q)
  (completed,cleanupResult) <- onceWith peer n
  lostHits <- readIORef effects
  observe "registered disposal runs" (case cleanupResult of DisposalFailed -> True; _ -> False)
  observe "retirement preserves completed history" (lostHits == 1 && accepted completed)
  Right zero <- pure (portable 0)
  (Finished _ (Refused _),DisposalFailed) <- onceWith peer zero
  (Finished uncertain (Failed TransportLost _),DisposalFailed) <- onceWith lost n
  observe "retirement preserves refusal and uncertain delivery" (effectEvidence uncertain == PossiblyIssued)
  failing <- closingLink peer
  primary <- try (withClient cfg failing (\_ -> fail "primary")) :: IO (Either IOError ((),Cleanup))
  observe "caller error wins over cleanup error" (case primary of Left e -> show e=="user error (primary)"; _ -> False)
  blocked <- newEmptyMVar
  deferred <- connection July2026 Http (const peer) (pure ()) (readMVar blocked)
  ((),ticket@Pending{}) <- withClient (cfg {closeGraceUs=20000}) deferred (\_ -> pure ())
  putMVar blocked ()
  Clean <- awaitCleanup ticket
  observe "bounded close returns a joinable ticket" True
  forM_ [(a,b,c,d) | a <- dates,b <- bindings,c <- dates,d <- bindings] $ \(a,b,c,d) -> do
    link <- connection a b (const peer) (pure ()) (pure ())
    verdict <- try (cleanScope (defaults c d (pure 0)) link (\_ -> pure ())) :: IO (Either IOError ())
    unless ((either (const False) (const True) verdict) == ((a,b)==(c,d))) (fail "profile matrix")
  observe "all sixteen profile and binding combinations" True

  -- A close wins while the final clock provider is parked.
  writeIORef effects 0
  armed <- newIORef False
  entered <- newEmptyMVar
  release <- newEmptyMVar
  exiting <- newEmptyMVar
  finished <- newEmptyMVar
  workerDone <- newEmptyMVar
  retired <- newEmptyMVar
  stopping <- newEmptyMVar
  let clock = do
        stall <- atomicModifyIORef' armed (\x -> (False,x))
        when stall (putMVar entered () >> takeMVar release)
        pure 0
      raceCfg = cfg {now=clock, beforeIssue= \p -> when (p==Invoke) (writeIORef armed True)}
  closing <- connection July2026 Http (const peer) (putMVar stopping ()) (putMVar retired True)
  parent <- forkIO $ do
    result <- try $ cleanScope raceCfg closing $ \c -> do
      _ <- forkIO (start c 3000 "north" >>= putMVar workerDone . finish)
      takeMVar entered
      putMVar exiting ()
    putMVar finished (result :: Either AsyncException ())
  takeMVar exiting
  takeMVar stopping
  waitBlocked parent
  killThread parent
  stopped <- takeMVar finished
  before <- readIORef effects
  putMVar release ()
  answer <- takeMVar workerDone
  after <- readIORef effects
  ranRetire <- takeMVar retired
  print (stopped,before,after,ranRetire,accepted answer)
  observe "close wins final issue and survives interrupted join"
    (stopped == Left ThreadKilled && before==0 && after==0 && ranRetire && case answer of Finished h (Failed ClosedScope _) -> effectEvidence h==NotIssued; _ -> False)

  -- Cancel a cooperative worker when the next input line is incomplete.
  writeIORef effects 0
  svc <- Author.service July2026 Stdio 0 "Unused" effects
  (input,writer) <- pipe
  (reader,output) <- pipe
  inHandler <- newEmptyMVar
  allow <- newEmptyMVar
  childDone <- newEmptyMVar
  serverDone <- newEmptyMVar
  let gate = putMVar inHandler () >> takeMVar allow
      run f = S.onValidated svc gate f `finally` putMVar childDone ()
  _ <- forkIO $ do
    result <- try (D.serve input output run)
    putMVar serverDone (result :: Either IOError ())
  let normal = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}},\"name\":\"shop.quote\",\"arguments\":{\"region\":\"north\",\"units\":3}}}\n"
  B.hPut writer normal
  hFlush writer
  takeMVar inHandler
  B.hPut writer "{"
  hClose writer
  exitState <- takeMVar serverDone
  atExit <- readIORef effects
  putMVar allow ()
  takeMVar childDone
  postExit <- readIORef effects
  print (exitState,atExit,postExit)
  observe "truncated input cancels and joins validated job"
    (atExit==0 && postExit==0 && case exitState of Left _ -> True; _ -> False)
  mapM_ hClose [input,output,reader]

  -- Lose acceptance of the initialized notification. The fixture has already
  -- committed Active. The next fresh operation must not reinitialize.
  legacy <- Author.service November2025 Http 0 "Unused" effects
  let loseReady frame = do
        response <- S.exchange legacy frame
        if is "notifications/initialized" frame then fail "lost acceptance" else pure response
  legacyConn <- fixture loseReady
  cleanScope old legacyConn $ \c -> do
    a <- finish <$> start c 3000 "north"
    b <- finish <$> start c 3000 "north"
    d <- finish <$> start c 3000 "north"
    let failure (Finished _ (Failed e _)) = Just e
        failure _ = Nothing
        retiredRun (Finished (History _ _ []) (Failed ReconnectRequired _)) = True
        retiredRun _ = False
    print (map failure [a,b,d])
    observe "lost initialized acceptance retires the November pair"
      (failure a == Just TransportLost && retiredRun b && retiredRun d)

  -- The same adapter may have independent business outcomes for identical
  -- frames. A single Awaiting handle is promised per Run, not per connection.
  c1 <- fixture peer
  cleanScope cfg c1 $ \c -> do
    Waiting _ first <- start c 3000 "wait"
    Waiting _ second <- start c 3000 "wait"
    a <- finish <$> resume first True
    b <- finish <$> resume second True
    observe "two independent waits complete in creation order"
      (accepted b && accepted a)
    Waiting _ earlier <- start c 3000 "wait"
    Waiting _ later <- start c 3000 "wait"
    reverseB <- finish <$> resume later True
    reverseA <- finish <$> resume earlier True
    observe "two independent waits complete in reverse order" (accepted reverseA && accepted reverseB)
  forM_ [3,4] $ \budget -> do
    c2 <- fixture peer
    cleanScope (cfg {maxAttempts=budget}) c2 $ \c -> do
      Done h (Failed Unfunded (Just raw)) <- start c 3000 "wait"
      observe "unfunded workflow keeps response without a dead permit"
        (case h of History _ (Terminated Unfunded) rs -> length rs==3 && field "requestState" raw /= Nothing; _ -> False)

  let mutate f (Response code hs raw) = case decodeStrict' raw of
        Just (Object v) | Just (Object res) <- K.lookup "result" v ->
          Response code hs (L.toStrict (encode (Object (K.insert "result" (Object (f res)) v))))
        _ -> Response code hs raw
      change target f req = do
        r <- peer req
        pure (if is target req then mutate f r else r)
  missing <- runOn cfg (change "tools/call" (K.delete "structuredContent"))
  (rejected,Clean) <- fixture peer >>= \link -> callOnce cfg link 3000 t
    (\_ -> Left "missing structured output" :: Either T.Text Integer) (Basket "north" n)
  let typed (Finished _ (Failed e _)) = Just e
      typed _ = Nothing
  print (typed missing,typed rejected)
  observe "missing output and application rejection have distinct origins"
    (typed missing==Just (OutputFailure ["structuredContent"] "missing structured output") && typed rejected==Just (Domain "missing structured output"))
  let malformedText = object ["type" .= String "text","text" .= String "fine","annotations" .= Bool False]
  badBlock <- runOn cfg (change "tools/call" (K.insert "content" (Array (pure malformedText))))
  observe "reject malformed known text metadata" (typed badBlock==Just BadContent)
  badRefusal <- runOn cfg (change "tools/call" (K.insert "isError" (Bool True) . K.insert "content" (Array (pure malformedText))))
  observe "validate metadata on refusal" (typed badRefusal==Just BadContent)
  broken <- runOn cfg (change "tools/call" (K.insert "structuredContent" (object ["currency" .= String "PLN","cents" .= Bool True])))
  observe "typed output path" (case typed broken of Just (OutputFailure ["structuredContent","cents"] _) -> True; _ -> False)
  let refineUsing f = do
        link <- fixture peer
        fst <$> callOnce cfg link 3000 t (f :: Money -> Either T.Text Integer) (Basket "north" n)
  threw <- refineUsing (\_ -> error "callback")
  long <- refineUsing (\_ -> Left (T.replicate 500000 "x"))
  observe "refinement exception and copied diagnostic bound"
    (typed threw==Just RefinementException && typed long==Just (Domain (T.replicate 160 "x")))

  -- Parent awaits a worker turn for a bounded time. A normal stalled peer is
  -- interruptible. The stop hook must fire before waiting for its lane.
  waitForStop <- newEmptyMVar
  inPeer <- newEmptyMVar
  childEnd <- newEmptyMVar
  closeSeen <- newIORef False
  let block _ f = do
        when (is "tools/call" f) (putMVar inPeer () >> readMVar waitForStop)
        peer f
  joined <- connection July2026 Http block (writeIORef closeSeen True >> putMVar waitForStop ()) (pure ())
  abandoned <- timeout 350000 $ cleanScope cfg joined $ \c -> do
    _ <- forkIO (start c 2500 "north" >>= putMVar childEnd . finish)
    takeMVar inPeer
  seen <- readIORef closeSeen
  issued <- takeMVar childEnd
  observe "issue wins and stop unblocks join"
    (abandoned==Just () && seen && accepted issued)
  -- A display-only tool is not constrained by Contract.tool's local name filter.
  let display remoteName = do
        originalName <- newIORef Nothing
        let fake frame@(Frame hs _) = do
              let complete fields = pure (Response 200 [] (L.toStrict (encode (object
                    ["jsonrpc" .= String "2.0","id" .= field "id" (body frame),
                    "result" .= object (("resultType" .= String "complete"):fields)]))))
              if is "tools/list" frame then complete
                ["tools" .= [object ["name" .= remoteName,"inputSchema" .= Contract.schema (Contract.input t)]],
                 "ttlMs" .= (200::Int),"cacheScope" .= String "private"]
              else if is "tools/call" frame then do
                writeIORef originalName (lookup "Mcp-Name" hs)
                complete ["content" .= ([]::[Value])]
              else peer frame
        link <- fixture fake
        cleanScope cfg link $ \c -> do
          displayRun <- newRun c
          Done _ (Accepted [] _) <- invokeContent displayRun 3000 remoteName (Contract.input t) (Basket "north" n)
          readIORef originalName
  plain <- display "shop.view"
  named <- display "Łódź"
  literal <- display "=?base64?bm9ydGg=?="
  padded <- display " pad "
  observe "display-only names use shared header encoder"
    (plain==Just "shop.view" && named==Just "=?base64?xYHDs2TFug==?=" && padded==Just "=?base64?IHBhZCA=?=" &&
     literal==Just "=?base64?PT9iYXNlNjQ/Ym05eWRHZz0/PQ==?=")
  -- A field description does not change the required names or types.
  let update k f obj = maybe obj (\v -> K.insert k (f v) obj) (K.lookup k obj)
      onObject f (Object o) = Object (f o)
      onObject _ x = x
      annotate k val = update "tools" (\v -> case v of
        Array xs -> Array (fmap (onObject (update "inputSchema" (onObject (update "properties"
          (onObject (update "region" (onObject (K.insert k val)))))))) xs)
        other -> other)
      describe = annotate "description" (String "Shipping region")
  described <- runOn cfg (change "tools/list" describe)
  observe "property descriptions preserve compatibility" (accepted described)
  wrong <- runOn cfg (change "tools/list" (annotate "type" (String "boolean")))
  unknown <- runOn cfg (change "tools/list" (annotate "pattern" (String ".*")))
  observe "mismatch differs from an unsupported constraint" (typed wrong==Just SchemaMismatch && typed unknown==Just UnsupportedSchema)
  -- Delay the second page past the first positive TTL. The original implementation
  -- must refuse invocation even when the second page has a longer TTL.
  ticks <- newIORef 0
  let page f = do
        r <- peer (catalogue f)
        if not (is "tools/list" f) then pure r
        else case field "params" (body f) >>= field "cursor" of
          Nothing -> pure (mutate (K.insert "nextCursor" (String "second") . K.insert "ttlMs" (Number 1)) r)
          _ -> do
            writeIORef ticks 2
            pure (mutate (K.insert "tools" (Array mempty)) r)
  aged <- runOn (cfg {now=readIORef ticks}) page
  observe "control rejects a later page that outlives the original observation" (typed aged==Just Stale)
  denied <- runOn cfg (change "tools/call" (K.insert "isError" (Bool True) . K.delete "content"))
  observe "control checks refusal content" (typed denied==Just BadContent)
  -- A service can explicitly expire between initialize and initialized.
  expiring <- Author.service November2025 Http 0 "Unused" effects
  let expireAtReady f = do
        when (is "notifications/initialized" f) (S.expireSession expiring)
        S.exchange expiring f
  expired <- runOn old expireAtReady
  print (case expired of Finished (History _ _ rs) _ -> map (\r -> (purpose r,status r)) rs; _ -> [])
  observe "expired initialized is rejected and recovery is attempted only once" (case expired of
    Finished (History _ _ rs) (Failed SessionExpired _) -> map status rs==map Just [200,404,200,404]
    _ -> False)
  -- HTTP status alone does not classify an error. Supply a valid matching
  -- method-not-found reply on November, keeping the real original service alive.
  stillHere <- Author.service November2025 Http 0 "Unused" effects
  let notThere f | is "tools/call" f = pure (Response 404 [] (L.toStrict (encode (object
                   ["jsonrpc" .= String "2.0","id" .= field "id" (body f),
                    "error" .= object ["code" .= (-32601::Int),"message" .= String "Method not found"]]))))
                 | otherwise = S.exchange stillHere f
  stuck <- fixture notThere
  cleanScope old stuck $ \c -> do
    first <- finish <$> start c 3000 "north"
    next <- finish <$> start c 3000 "north"
    print (typed first,typed next)
    observe "retain correlated error, failed recovery and terminal connection state"
      (typed next == Just ReconnectRequired && case first of
         Finished (History _ _ rs) (Failed SessionExpired (Just err)) ->
           field "code" err == Just (Number (-32601)) && map status rs==map Just [200,202,200,404,409] &&
           case cause (last rs) of Just (PeerError (-32600) _) -> True; _ -> False
         _ -> False)

  -- Interrupt both the pre-issue hook and a delivered request for each leg.
  forM_ [Handshake,Ready] $ \leg -> forM_ [False,True] $ \afterDelivery -> do
    target <- Author.service November2025 Http 0 "Unused" effects
    paused <- newEmptyMVar
    lock <- newEmptyMVar
    exited <- newEmptyMVar
    let hold = putMVar paused () >> readMVar lock
        hook purpose' = when (leg == purpose' && not afterDelivery) hold
        adapter frame = do
          r <- S.exchange target frame
          when (afterDelivery && is (if leg==Handshake then "initialize" else "notifications/initialized") frame) hold
          pure r
    link <- fixture adapter
    cleanScope (old {beforeIssue=hook}) link $ \client -> do
      tid <- forkFinally (start client 3000 "north" >> pure ()) (putMVar exited)
      takeMVar paused
      killThread tid
      Left _ <- takeMVar exited
      putMVar lock ()
      again <- start client 3000 "north"
      case (leg,afterDelivery) of
        (Handshake,False) -> observe "pre-issue handshake interruption permits fresh setup" (accepted (finish again))
        _ -> observe ("issued initialization " ++ show (leg,afterDelivery) ++ " retires connection")
               (case again of Done (History _ _ []) (Failed ReconnectRequired _) -> True; _ -> False)
  fresh <- Author.service November2025 Http 0 "Unused" effects
  runOn old (S.exchange fresh) >>= observe "fresh November endpoint still succeeds" . accepted

  -- Hold one admitted job while a sibling fails writing its committed reply.
  (incoming,writeEnd) <- pipe
  (readEnd,outgoing) <- pipe
  hClose readEnd
  posted <- newEmptyMVar
  blockedJob <- newEmptyMVar
  gone <- newEmptyMVar
  ended <- newEmptyMVar
  let failingWriter frame = case field "id" (body frame) of
        Just (Number 1) -> (putMVar posted () >> readMVar blockedJob) `finally` putMVar gone ()
        _ -> pure (Response 200 [] "{}")
  _ <- forkFinally (D.serve incoming outgoing failingWriter) (putMVar ended)
  B.hPut writeEnd normal
  hFlush writeEnd
  takeMVar posted
  B.hPut writeEnd "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\"}\n"
  hFlush writeEnd
  Left _ <- takeMVar ended
  stoppedJob <- tryTakeMVar gone
  observe "failed worker write aborts reader and joins sibling" (stoppedJob == Just ())
  mapM_ hClose [incoming,writeEnd]
  _ <- try (hClose outgoing) :: IO (Either IOError ())

  -- Re-listing may consume another page. Refuse before a futile second list.
  forM_ [5,6] $ \budget -> do
    step <- newIORef False
    let multi f = do
          r <- peer (catalogue f)
          resumed <- readIORef step
          when (is "tools/call" f) (writeIORef step True)
          if resumed && is "tools/list" f && (field "params" (body f) >>= field "cursor") == Nothing
            then pure (mutate (K.insert "nextCursor" (String "second") . K.insert "tools" (Array mempty)) r)
            else pure r
    link <- fixture multi
    cleanScope (cfg {maxAttempts=budget}) link $ \c -> do
      Waiting _ k <- start c 3000 "wait"
      result <- finish <$> resume k True
      observe ("multi-page follow-up budget " ++ show budget) (if budget==6 then accepted result
        else case result of Finished (History _ _ rs) (Failed Unfunded _) -> length rs==4; _ -> False)
  expiry <- newIORef 0
  expLink <- fixture peer
  cleanScope (cfg {now=readIORef expiry}) expLink $ \client -> do
    Waiting _ k <- start client 3000 "wait"
    writeIORef expiry 3000
    Done (History _ _ rs) (Failed Deadline _) <- resume k True
    observe "expired continuation sends no additional frames" (length rs==3)

  -- Silence alone is insufficient. Verify the cancelled job has actually
  -- unwound while the same reader is still accepting work.
  (inH,sendH) <- pipe
  (recvH,outH) <- pipe
  running <- newEmptyMVar
  parked <- newEmptyMVar
  unwound <- newEmptyMVar
  stopServer <- newEmptyMVar
  let cancellable _ = (putMVar running () >> readMVar parked) `finally` putMVar unwound ()
  _ <- forkFinally (D.serve inH outH cancellable) (putMVar stopServer)
  B.hPut sendH normal
  hFlush sendH
  takeMVar running
  B.hPut sendH "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1}}\n"
  hFlush sendH
  released <- timeout 1000000 (readMVar unwound)
  observe "cancelled worker unwinds before EOF" (released==Just ())
  hClose sendH
  Right () <- takeMVar stopServer
  mapM_ hClose [inH,recvH,outH]

  -- Drop the reply after settlement. Only a valid quantity may commit.
  counted <- newIORef 0
  (tracked,audit) <- Author.observedService July2026 Http 0 "Region" counted
  let dropped frame = do
        trackedReply <- S.exchange tracked frame
        if is "tools/call" frame then fail "lost after settlement" else pure trackedReply
  forM_ [zero,n] $ \units' -> do
    link <- fixture dropped
    (Finished h (Failed TransportLost _),Clean) <- callOnce cfg link 3000 t pln (Basket "slow" units')
    observe "lost delayed reply preserves uncertainty" (effectEvidence h==PossiblyIssued)
  auditTrail <- audit
  effectsSeen <- readIORef counted
  observe "only the second delayed attempt committed" (auditTrail==(2,[2]) && effectsSeen==1)
  capped <- Author.service July2026 Http 0 "Region" counted
  slots <- fixture (S.exchange capped)
  cleanScope cfg slots $ \c -> do
    Waiting _ firstStep <- start c 3000 "wait"
    forM_ [2..16::Int] $ \_ -> do
      Waiting _ _ <- start c 3000 "wait"
      pure ()
    Done _ (Refused _) <- start c 3000 "wait"
    settled <- finish <$> resume firstStep True
    observe "reservation capacity preserves the oldest live workflow" (accepted settled)
