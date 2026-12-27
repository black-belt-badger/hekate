{-# LANGUAGE OverloadedStrings #-}
{-# OPTIONS_GHC -Wno-missing-signatures -Wno-name-shadowing #-}
module Main where
import Control.Concurrent
import Control.Exception
import Control.Monad
import Data.Aeson (toJSON,Value(..),decodeStrict',encode,object,(.=))
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import Data.IORef
import System.IO
import Hekate.Client.Engine
import Hekate.Contract (Revision(..),portable)
import QuoteTerms (Terms(..))
import qualified Hekate.Server.Engine as S
import qualified Author
import Consumer
import qualified QuoteTerms

record label ok = unless ok (fail label) >> putStrLn ("PASS "++label)
key k (Object o) = K.lookup k o
key _ _ = Nothing
req (Frame _ b) = maybe Null id (decodeStrict' b)
is m f = key "method" (req f) == Just (String m)
bytes :: Value -> B.ByteString
bytes = L.toStrict . encode
cfg = (defaults July2026 Http (pure 0)) {revisionKey=Just "example.org/offerRevision"}
legacy = defaults November2025 Http (pure 0)
good (Finished _ (Accepted 750 _)) = True
good _ = False
summary (History _ phase rows) = (phase,[(purpose r,status r,cause r,recovery r) | r<-rows])
run c = finish <$> start c 2000 "north"
main = do
  hSetBuffering stdout LineBuffering
  Right spec <- pure quote
  Right n <- pure (portable 3)
  let basket = Basket "north" n
  -- Pause exactly in the fourth action of Incoming, after validated correlation.
  forM_ ["normal","raise","block","expire","expire-block","expire-raise","peer-block","peer-normal","peer-raise"] $ \(mode::String) -> do
    hits <- newIORef (0::Int)
    released <- newIORef (0::Int)
    gate <- newEmptyMVar
    service <- Author.service November2025 Http 0 "Region" hits
    let bridge _ f = do
          Response code hs b <- S.exchange service f
          let business = is "tools/call" f
              expire = business && mode `elem` ["expire","expire-block","expire-raise"]
              cleanup = when business $ do
                modifyIORef' released (+1)
                when (mode `elem` ["raise","expire-raise","peer-raise"]) (fail "failed exchange release")
                when (mode `elem` ["block","expire-block","peer-block"]) (takeMVar gate)
          when expire (S.expireSession service)
          let err = bytes (object ["jsonrpc".=String "2.0","id".=key "id" (req f),
                                    "error".=object ["code".=(-32601::Int),"message".=String "expired"]])
          pure (Incoming (if expire then 404 else code) hs (pure (Right (if expire || (business && mode `elem` ["peer-normal","peer-block","peer-raise"]) then err else b))) cleanup)
    link <- httpConnection November2025 bridge (pure ()) (pure ())
    ((),settled) <- withClient legacy link $ \client -> do
      op <- newRun client
      first <- finish <$> invoke op 180 spec pln basket
      h@(History _ phase rows) <- history op
      raw <- sessionError op
      [row] <- pure (filter ((==Invoke) . purpose) rows)
      count <- readIORef hits
      stopCount <- readIORef released
      let fresh = isFresh first
      print (mode,summary h,evidence row,bodyIssue row,count,stopCount,raw/=Nothing,fresh)
      let fault = mode `notElem` ["normal","expire","peer-normal"]
          releaseState | not fault = Released
                       | mode `elem` ["raise","expire-raise","peer-raise"] = ReleaseFailed
                       | otherwise = ReleaseTimedOut
      record ("release "++mode) (count==1 && stopCount==1 && evidence row==Correlated &&
        exchangeRelease row==Just releaseState && case mode of
          "expire" -> recovery row==Just Recovered
          _ | mode `elem` ["peer-normal","peer-block","peer-raise"] -> case first of Finished _ (Failed (PeerError (-32601) _) (Just _)) -> True; _ -> False
          _ | mode `elem` ["expire-block","expire-raise"] ->
                phase==Terminated SessionExpired && recovery row==Just (RecoveryFailed ReleaseFailure) && raw/=Nothing
            | otherwise -> fresh && phase==Complete)
      when fault $ do
        Finished (History _ _ []) (Failed ReconnectRequired _) <- run client
        History _ _ final <- history op
        effects <- readIORef hits
        record "quarantine prevents reuse and settles recovery"
          (all ((/=Just Recovering) . recovery) final && effects==1)
    print (mode,show settled)
    record "endpoint reports exchange retirement" (case settled of
      Clean -> mode `elem` ["normal","expire","peer-normal"]
      Quarantined ReleaseTimedOut Clean -> mode `elem` ["block","expire-block","peer-block"]
      Quarantined ReleaseFailed Clean -> mode `elem` ["raise","expire-raise","peer-raise"]
      _ -> False)
  -- Interrupt release itself after the normal response or an expired pairing.
  forM_ [(False,False),(True,False),(False,True)] $ \(expired,peer) -> do
    hits <- newIORef 0
    entered <- newEmptyMVar
    paused <- newEmptyMVar
    done <- newEmptyMVar
    service <- Author.service November2025 Http 0 "Region" hits
    let bridge _ f = do
          Response code hs b <- S.exchange service f
          let business = is "tools/call" f
          let err = bytes (object ["jsonrpc".=String "2.0","id".=key "id" (req f),
                                   "error".=object ["code".=(-32601::Int),"message".=String "missing"]])
          pure (Incoming (if expired && business then 404 else code) hs (pure (Right (if business && peer then err else b)))
             (when business (putMVar entered () >> takeMVar paused)))
    link <- httpConnection November2025 bridge (pure ()) (pure ())
    ((),Quarantined ReleaseInterrupted Clean) <- withClient (legacy {releaseGraceUs=2000000}) link $ \client -> do
      op <- newRun client
      worker <- forkFinally (finish <$> invoke op 3000 spec pln basket) (putMVar done)
      takeMVar entered
      killThread worker
      Left err <- takeMVar done
      History _ _ rows <- history op
      Finished _ (Failed ReconnectRequired _) <- run client
      count <- readIORef hits
      record "cancel during release settles and retires" (count==1 && fromException err==Just ThreadKilled &&
        exchangeRelease (last rows)==Just ReleaseInterrupted &&
        (not peer || cause (last rows)==Just (PeerError (-32601) "missing")) &&
        recovery (last rows)==(if expired then Just (RecoveryFailed Interrupted) else Nothing))
    pure ()
  -- Result publication precedes a blocked exchange finalizer.
  do
    hits <- newIORef 0
    service <- Author.service July2026 Http 0 "Region" hits
    entered <- newEmptyMVar
    paused <- newEmptyMVar
    done <- newEmptyMVar
    let bridge _ f = do
          Response code hs b <- S.exchange service f
          pure (Incoming code hs (pure (Right b)) (when (is "tools/call" f) (putMVar entered () >> takeMVar paused)))
    link <- httpConnection July2026 bridge (pure ()) (pure ())
    call <- prepareCall (cfg {releaseGraceUs=2000000}) link 1000 spec pln basket
    let view = observer call
    worker <- forkFinally (execute call) (putMVar done)
    takeMVar entered
    Just first <- pollResult view
    killThread worker
    Left err <- takeMVar done
    Quarantined ReleaseInterrupted Clean <- awaitCompletion (completion link)
    Just retained@(Finished (History _ _ rows) _) <- pollResult view
    Left (_::IOError) <- try (execute call)
    count <- readIORef hits
    record "result survives interrupted exchange release without re-execution"
      (good first && good retained && fromException err==Just ThreadKilled && count==1 &&
       exchangeRelease (last rows)==Just ReleaseInterrupted)
  -- The observer exists before dispatch, even if a worker never returns.
  forM_ [False,True] $ \after -> do
    hits <- newIORef 0
    service <- Author.service July2026 Http 0 "Region" hits
    gate <- newEmptyMVar
    arrived <- newEmptyMVar
    done <- newEmptyMVar
    let pause = putMVar arrived () >> takeMVar gate
        bridge f = do
          r <- S.exchange service f
          when (after && is "tools/call" f) pause
          pure r
        before k = when (not after && k==Invoke) pause
    link <- fixture bridge
    call <- prepareCall (cfg {beforeIssue=before}) link 2000 spec pln basket
    let view = observer call
    Nothing <- callHistory view
    tid <- forkFinally (execute call) (putMVar done)
    takeMVar arrived
    killThread tid
    Left err <- takeMVar done
    observed <- pollResult view
    Just snapshot <- callHistory view
    Clean <- awaitCompletion (completion link)
    count <- readIORef hits
    print ("worker killed"::String,after,observed,show err,count)
    record "owner distinguishes unissued from possible effect" (effectEvidence snapshot==(if after then PossiblyIssued else NotIssued) && observed==Nothing && count==fromEnum after && fromException err==Just ThreadKilled)
  -- A supplied clock faults at different gates.
  forM_ [1,2,3,4] $ \which -> do
    samples <- newIORef (0::Int)
    hits <- newIORef 0
    service <- Author.service July2026 Http 0 "Region" hits
    link <- fixture (S.exchange service)
    let clock = do
          i <- atomicModifyIORef' samples (\j->(j+1,j+1))
          when (i==which) (fail "clock")
          pure 0
    ((),Clean) <- withClient (cfg {now=clock}) link $ \client -> do
      op <- newRun client
      Left (_::IOError) <- try (invoke op 2000 spec pln basket)
      h@(History _ phase _) <- history op
      print ("clock sample"::String,which,summary h)
      record "clock failures are consistent at every gate" (phase==Terminated ClockFailure)
    pure ()
  -- Arm the clock only after a 404 head and body have been processed.
  do
    hits <- newIORef 0
    service <- Author.service November2025 Http 0 "Region" hits
    armed <- newIORef False
    let bridge _ frame = do
          Response code hs b <- S.exchange service frame
          let effect = is "tools/call" frame
          pure (Incoming (if effect then 404 else code) hs (pure (Right b)) (when effect (writeIORef armed True)))
        clock = do
          broken <- readIORef armed
          when broken (fail "recovery clock")
          pure 0
    link <- httpConnection November2025 bridge (pure ()) (pure ())
    ((),Clean) <- withClient (legacy {now=clock}) link $ \client -> do
      Finished (History _ (Terminated SessionExpired) rows) (Failed SessionExpired _) <- run client
      count <- readIORef hits
      record "recovery clock preserves the primary diagnosis" (count==1 &&
        map purpose rows==[Handshake,Ready,List,Invoke] && status (last rows)==Just 404 &&
        recovery (last rows)==Just (RecoveryFailed ClockFailure))
    pure ()
  -- Check the handler count independently of the shape of the error.
  forM_ ["omitted","valid","malformed","incomplete","unrelated","responses","object","level","progress","sampling","valid-level","tools","form","extensions","experimental","roots","valid-nested"] $ \(variant::String) -> do
    hits <- newIORef 0
    service <- Author.service July2026 Http 0 "Region" hits
    let goodInfo = object ["name".=String "shop","version".=String "1"]
        capabilities value = inside "_meta" (add "io.modelcontextprotocol/clientCapabilities" value)
        update = case variant of
          "valid" -> inside "_meta" (add "io.modelcontextprotocol/clientInfo" goodInfo)
          "malformed" -> inside "_meta" (add "io.modelcontextprotocol/clientInfo" (Bool False))
          "incomplete" -> inside "_meta" (add "io.modelcontextprotocol/clientInfo" (object ["name".=String "shop"]))
          "unrelated" -> inside "_meta" (add "example.org/unrelated" (Bool True))
          "tools" -> capabilities (object ["sampling".=object ["tools".=Null]])
          "form" -> capabilities (object ["elicitation".=object ["form".=Bool True]])
          "extensions" -> capabilities (object ["extensions".=object ["vendor".=Bool True]])
          "experimental" -> capabilities (object ["experimental".=object ["vendor".=Null]])
          "roots" -> capabilities (object ["roots".=Bool True])
          "valid-nested" -> capabilities (object ["sampling".=object ["tools".=object []],"extensions".=object ["vendor".=object []]])
          "level" -> inside "_meta" (add "io.modelcontextprotocol/logLevel" (Bool True))
          "valid-level" -> inside "_meta" (add "io.modelcontextprotocol/logLevel" (String "warning"))
          "progress" -> inside "_meta" (add "progressToken" (object []))
          "sampling" -> inside "_meta" (add "io.modelcontextprotocol/clientCapabilities" (object ["sampling".=Bool False]))
          "responses" -> add "inputResponses" (Bool True)
          "object" -> add "inputResponses" (object [])
          _ -> id
        bridge f@(Frame hs _) | is "tools/call" f = S.exchange service (Frame hs (bytes (inside "params" update (req f))))
                               | otherwise = S.exchange service f
    link <- fixture bridge
    (decision,Clean) <- withClient cfg link run
    count <- readIORef hits
    record ("request projection "++variant) (if variant `elem` ["valid","omitted","unrelated","valid-level","valid-nested"]
      then good decision && count==1 else case decision of
        Finished _ (Failed (PeerError (-32602) _) _) -> count==0
        _ -> False)
  -- Mutate only declarations carried on the fresh page.
  forM_ ["same","description","units","revision","revision-value","other","irrelevant","whitespace"] $ \(kind::String) -> do
    hits <- newIORef 0
    service <- Author.service July2026 Http 0 "Region" hits
    pages <- newIORef (0::Int)
    let change k (Object vals) = Object $ case kind of
          "whitespace" | k>0 -> K.insert "description" (String " Total  in PLN minor  units ") vals
          "description" | k>0 -> K.insert "description" (String "Revised") vals
          "revision-value" -> K.insert "_meta" (object ["example.org/offerRevision".=String (if k==0 then "one" else "two")]) vals
          "revision" | k>0 -> K.insert "_meta" (object ["example.org/offerRevision".=String "2"]) vals
          "units" -> adjust (inside "properties" (inside "units" (add "description" (String (if k==0 then "individual items" else "cartons of 100"))))) "inputSchema" vals
          _ -> vals
        change _ v = v
        exchange f = do
          original@(Response code hs b) <- S.exchange service f
          if not (is "tools/list" f) then pure original else do
            k <- atomicModifyIORef' pages (\i->(i+1,i))
            Just (Object top) <- pure (decodeStrict' b)
            Just (Object result) <- pure (K.lookup "result" top)
            Just [def] <- pure (K.lookup "tools" result >>= one)
            let unrelated = add "name" (String "other") (add "_meta" (object ["example.org/offerRevision".=False]) def)
                extras = [if kind=="other" then unrelated else add "name" (String "other") def | kind `elem` ["other","irrelevant"]]
                updated=Object (K.insert "tools" (array (change k def:extras)) result)
            pure (Response code hs (bytes (Object (K.insert "result" updated top))))
    link <- fixture exchange
    ((),Clean) <- withClient cfg link $ \client -> do
      a <- start client 3000 "wait"
      case a of
        Waiting _ k -> do
          Done h decision <- resume k True
          count <- readIORef hits
          print (kind,offer k,summary h,count)
          record ("terms "++kind) (case decision of
            Accepted 750 _ -> count==1 && kind `elem` ["same","other","irrelevant","whitespace"]
            Failed OfferChanged _ -> count==0 && kind `elem` ["description","units","revision","revision-value"]
            _ -> False)
        _ -> fail "unexpected first round"
    pure ()
  -- Exercise the same generic notification with the very same assigned ID.
  do
    hits <- newIORef 0
    service <- Author.service November2025 Http 0 "Region" hits
    let rpc ident method params = bytes (object (["jsonrpc".=String "2.0","method".=String method,"params".=params] ++ maybe [] (\i->["id".=(i::Int)]) ident))
        version = "2025-11-25"
        hello = object ["protocolVersion".=String version,"clientInfo".=object ["name".=String "review","version".=String "1"],"capabilities".=object []]
    Response 200 hs _ <- S.exchange service (Frame [] (rpc (Just 1) "initialize" hello))
    let send ident method = S.exchange service (Frame (("MCP-Protocol-Version",version):hs) (rpc ident method (object [])))
    Response 202 _ _ <- send Nothing "notifications/initialized"
    forM_ [False,True] $ \expired -> do
      when expired (S.expireSession service)
      Response listStatus _ _ <- send (Just (if expired then 3 else 2)) "tools/list"
      Response status _ b <- send Nothing "notifications/example"
      print ("November expired"::String,expired,listStatus,status,B.length b)
      record "notification tracks expiry" (listStatus==(if expired then 404 else 200) && status==(if expired then 404 else 202) && B.null b)
  -- Typed approvals go through the public publisher as well as the client.
  Right price <- pure (portable 250)
  Right changedPrice <- pure (portable 251)
  let original = Terms "v1" "item" price "PLN"
  forM_ [("same",original),("amount",original {unitPrice=changedPrice}),
         ("unit",original {unitName="carton"}),("currency",original {currencyCode="EUR"}),
         ("revision",original {termsRevision="v2"}),("late",original {termsRevision="v3"}),
         ("no-approval",original),("decline",original),("wrong",original)] $ \(label::String,changed) -> do
    hits <- newIORef 0
    initial <- QuoteTerms.publish original hits
    later <- QuoteTerms.publish changed hits
    useNew <- newIORef False
    let bridge frame = do
          switched <- readIORef useNew
          S.exchange (if switched && (label/="late" || is "tools/call" frame) then later else initial) frame
    link <- fixture bridge
    ((),Clean) <- withClient cfg link $ \c -> do
      Right first <- QuoteTerms.propose c 3000 original basket
      let grant = QuoteTerms.consent . QuoteTerms.review
      QuoteTerms.ReviewReady <- QuoteTerms.submit first (grant first)
      Just k <- QuoteTerms.takeReview first
      writeIORef useNew (label/="same")
      decision <- case label of
        "no-approval" -> do
          Done h outcome <- start c 3000 "north"
          pure (QuoteTerms.Settled h outcome)
        "decline" -> QuoteTerms.refuse k
        "wrong" -> QuoteTerms.submit k (grant first)
        _ -> QuoteTerms.submit k (grant k)
      count <- readIORef hits
      case decision of
        QuoteTerms.Settled _ o -> print (label,count,o)
        QuoteTerms.Rejected why -> print (label,count,why)
        _ -> fail "unexpected continuation"
      record ("explicit approval "++label) (case decision of
        QuoteTerms.Settled _ (Accepted 750 _) -> count==1 && label=="same"
        QuoteTerms.Rejected Declined -> count==0 && label=="decline"
        QuoteTerms.Rejected OfferChanged -> count==0 && label=="wrong"
        QuoteTerms.Settled _ (Failed (PeerError (-32602) _) _) -> count==0 && label `elem` ["late","no-approval"]
        QuoteTerms.Settled _ (Failed OfferChanged _) -> count==0 && label `elem` ["amount","unit","currency","revision"]
        _ -> False)
    pure ()
  -- A longer configured allowance must actually permit a slow first sample.
  do
    hits <- newIORef 0
    service <- Author.service July2026 Http 0 "Region" hits
    first <- newIORef True
    let sample = do
          wait <- atomicModifyIORef' first (\v->(False,v))
          when wait (threadDelay 100000)
          pure 0
    link <- fixture (S.exchange service)
    (value,Clean) <- withClient (cfg {now=sample,sampleGraceUs=700000}) link run
    record "custom first sample allowance exceeds default" (good value)
  where
    isFresh (Finished _ (Accepted 750 _)) = True
    isFresh _ = False
    inside k f (Object o) = Object (adjust f k o)
    inside _ _ v = v
    add k v (Object o) = Object (K.insert k v o)
    add _ _ v = v
    array xs = toJSON (xs::[Value])
    one (Array xs) = Just (foldr (:) [] xs)
    one _ = Nothing
    adjust f k o = maybe o (\v->K.insert k (f v) o) (K.lookup k o)
