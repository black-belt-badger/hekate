{-# LANGUAGE OverloadedStrings #-}
{-# OPTIONS_GHC -Wno-missing-signatures -Wno-name-shadowing #-}
module Main where
import Control.Concurrent
import Control.Monad
import Control.Exception (fromException,AsyncException(..))
import GHC.Clock (getMonotonicTimeNSec)
import Data.Aeson (Value(..),decodeStrict',encode,object,(.=))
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
import qualified QuoteTerms as Q

key k (Object o) = K.lookup k o
key _ _ = Nothing
req (Frame _ b) = maybe Null id (decodeStrict' b)
is m f = key "method" (req f) == Just (String m)
bytes :: Value -> B.ByteString
bytes = L.toStrict . encode
cfg rev = defaults rev Http (pure 0)
tag (Accepted a _) = "accepted " ++ show a
tag (Failed why _) = show why
tag (Refused _) = "refused"
phase (History _ p _) = p
lastRow (History _ _ rows) = last rows
check label test = unless test (fail label) >> putStrLn ("PASS "++label)
grant = Q.consent . Q.review
millis :: IO Integer
millis = fmap ((`div` 1000000) . toInteger) getMonotonicTimeNSec
call :: Frame -> Bool
call (Frame _ body) = "\"method\":\"tools/call\"" `B.isInfixOf` body
main = do
  hSetBuffering stdout LineBuffering
  Right spec <- pure quote
  Right three <- pure (portable 3)
  Right ten <- pure (portable 10)
  Right price <- pure (portable 250)
  Right higher <- pure (portable 251)
  let original=Terms "v1" "item" price "PLN"
      basket=Basket "north" three
  -- No transport work at proposal time. Equal display values do not identify orders.
  do
    hits <- newIORef 0
    frames <- newIORef (0::Int)
    svc <- Q.publish original hits
    link <- fixture (\f -> modifyIORef' frames (+1) >> S.exchange svc f)
    ((),Clean) <- withClient (cfg July2026) link $ \client -> do
      let plan = Q.propose client 3000 original
      Right a <- plan basket
      Right same <- plan basket
      Right larger <- plan (Basket "north" ten)
      Q.Rejected OfferChanged <- Q.submit larger (grant a)
      Q.Rejected OfferChanged <- Q.submit same (grant a)
      Q.Rejected Declined <- Q.refuse larger
      Q.Rejected AlreadyUsed <- Q.submit larger (grant larger)
      Right zero <- pure (portable 0)
      Right huge <- pure (portable 9007199254740991)
      Left _ <- plan (Basket "north" zero)
      Left _ <- plan (Basket "north" huge)
      n <- readIORef frames
      let d=Q.details (Q.review a)
      check "review precedes all dispatch and binds the order" (n==0 && Q.quantity d==three && Q.area d=="north" &&
        Q.order d/=Q.order (Q.details (Q.review same)) && Q.epochAtReview d==Just 0 && Q.generation d==0 && Q.terms d==original && Q.total d==either (error.show) id (portable 750))
      Q.ReviewReady <- Q.submit a (grant a)
      Just k <- Q.takeReview a
      Q.Rejected AlreadyUsed <- Q.submit a (grant a)
      Q.Rejected OfferChanged <- Q.submit k (grant a)
      Q.ReviewReady <- Q.submit same (grant same)
      Just k2 <- Q.takeReview same
      Q.Rejected OfferChanged <- Q.submit k2 (grant k)
      Q.Settled _ (Accepted 750 _) <- Q.submit k (grant k)
      Q.Rejected AlreadyUsed <- Q.submit k (grant k)
      Just (NeedsInput _) <- Q.watch a >>= pollResult
      kView <- Q.watch k
      Just (Finished _ (Accepted 750 _)) <- pollResult kView
      count <- readIORef hits
      check "scoped consent is affine across generations" (Q.order d==Q.order (Q.details (Q.review k)) && generationOf kView==1 && count==1)
    pure ()
  forM_ [Http,Stdio] $ \binding -> forM_ [November2025,July2026] $ \rev -> do
    ctx <- newContext
    link <- connection rev binding (\_ _ -> fail "unexpected dispatch") (pure ()) (pure ())
    ((),Clean) <- withClient ((defaults rev binding (pure 0)){context=ctx}) link $ \client -> do
      Right p <- Q.propose client 3000 original basket
      rotate ctx
      Q.Settled (History _ _ []) (Failed why _) <- Q.submit p (grant p)
      check ("explicit contract "++show (rev,binding)) (why==if rev==November2025 then UnsupportedAgreement else ContextChanged)
    pure ()
  forM_ ["same","late-price","late-currency","late-unit","late-revision","more","less","currency"] $ \(mode::String) -> do
    hits <- newIORef 0
    let variant=case mode of
          "more" -> Q.Adjust 1
          "less" -> Q.Adjust (-1)
          "currency" -> Q.ChangeCurrency
          _ -> Q.Immediate
        changed=case mode of
          "late-price" -> original {unitPrice=higher}
          "late-currency" -> original {currencyCode="EUR"}
          "late-unit" -> original {unitName="box"}
          "late-revision" -> original {termsRevision="v2"}
          _ -> original
    initial <- Q.publishWith Http variant original hits
    other <- Q.publishWith Http variant changed hits
    link <- fixture (\f -> S.exchange (if changed/=original && call f then other else initial) f)
    ((),Clean) <- withClient (cfg July2026) link $ \client -> do
      Right p <- Q.propose client 3000 original basket
      before <- readIORef hits
      first <- Q.submit p (grant p)
      decision <- case first of
        Q.ReviewReady -> do
          Just k <- Q.takeReview p
          Q.submit k (grant k)
        otherDecision -> pure otherDecision
      count <- readIORef hits
      check ("agreement "++mode) (before==0 && case decision of
        Q.Settled _ (Failed (PeerError (-32602) _) _) -> count==0 && changed/=original
        Q.Settled _ (Accepted 750 _) -> count==1 && mode=="same"
        Q.Reconcile h _ -> count==1 && purpose (lastRow h)==FollowUp && mode `elem` ["more","less","currency"]
        _ -> False)
    pure ()
  -- Interrupt release after committing a checked result, with both positive and negative outcomes.
  forM_ ["normal","kill","peer","refusal"] $ \(mode::String) -> do
    hits <- newIORef 0
    svc <- Q.publish original hits
    entered <- newEmptyMVar
    paused <- newEmptyMVar
    let bridge _ f = do
          Response code hs b <- S.exchange svc f
          n <- readIORef hits
          let final = call f && n==1
              retirement = when final (putMVar entered () >> takeMVar paused)
              reply field = bytes (object ["jsonrpc".=String "2.0","id".=key "id" (req f),field])
              body | final && mode=="peer" = reply ("error".=object ["code".=(-32602::Int),"message".=String "bad"])
                   | final && mode=="refusal" = reply ("result".=object ["isError".=True,"content".= ([]::[Value]),"resultType".=String "complete"])
                   | otherwise = b
          pure (Incoming code hs (pure (Right body)) retirement)
    link <- httpConnection July2026 bridge (pure ()) (pure ())
    (view,clean) <- withClient ((cfg July2026){releaseGraceUs=2000000}) link $ \client -> do
      Right p <- Q.propose client 3000 original basket
      Q.ReviewReady <- Q.submit p (grant p)
      Just k <- Q.takeReview p
      view <- Q.watch k
      done <- newEmptyMVar
      worker <- forkFinally (Q.submit k (grant k)) (putMVar done)
      takeMVar entered
      Just (Finished h value) <- pollResult view
      check ("published before release "++mode) (exchangeRelease (lastRow h)==Nothing && case value of
        Accepted 750 _ -> mode `elem` ["normal","kill"]
        Refused _ -> mode=="refusal"
        Failed (PeerError (-32602) _) _ -> mode=="peer"
        _ -> False)
      if mode=="normal" then putMVar paused () else killThread worker
      answer <- takeMVar done
      check "worker termination" (either (\e -> fromException e==Just ThreadKilled) (const (mode=="normal")) answer)
      Just (Finished _ same) <- pollResult view
      check "published outcome stable" (value==same)
      pure view
    Just (Finished h _) <- pollResult view
    count <- readIORef hits
    check "scoped release accounted once" (count==1 && case clean of
      Clean -> mode=="normal" && exchangeRelease (lastRow h)==Just Released
      Quarantined ReleaseInterrupted Clean -> mode/="normal" && exchangeRelease (lastRow h)==Just ReleaseInterrupted
      _ -> False)
  forM_ ["normal","raise","timeout","slow","expiry","kill","close"] $ \(mode::String) -> do
    hits <- newIORef 0
    svc <- Author.service July2026 Http 0 "Region" hits
    tick <- newIORef 0
    entered <- newEmptyMVar
    paused <- newEmptyMVar
    let bridge _ f = do
          Response code hs b <- S.exchange svc f
          let release = when (call f) $ case mode of
                "raise" -> fail "release"
                "timeout" -> threadDelay 500000
                "slow" -> threadDelay 160000
                "expiry" -> writeIORef tick 3000
                "kill" -> putMVar entered () >> takeMVar paused
                "close" -> putMVar entered () >> takeMVar paused
                _ -> pure ()
          pure (Incoming code hs (pure (Right b)) release)
    link <- httpConnection July2026 bridge (when (mode=="close") (putMVar paused ())) (pure ())
    let settings = (cfg July2026){now=readIORef tick,releaseGraceUs=if mode=="timeout" then 40000 else 900000}
    (view,_) <- withClient settings link $ \client -> do
      step <- prepareStep client 3000 spec pln (Basket "wait" three)
      view <- stepObserver step
      if mode `elem` ["kill","close"] then do
        done <- newEmptyMVar
        worker <- forkFinally (perform step) (putMVar done)
        takeMVar entered
        Just (History _ (Retiring 1) _) <- callHistory view
        Nothing <- pollResult view
        when (mode=="kill") (killThread worker >> void (takeMVar done))
      else do
        result <- perform step
        found <- claimNext step
        n <- traverse (fmap generationOf . nextObserver) found
        check ("permit after release "++mode) (case result of
          NeedsInput h -> phase h==Awaiting 1 && n==Just 1 && mode `elem` ["normal","slow"]
          Finished h (Failed why (Just _)) -> phase h==Terminated why && n==Nothing &&
            ((mode `elem` ["raise","timeout"] && why==ReconnectRequired) || (mode=="expiry" && why==Deadline))
          _ -> False)
      pure view
    Just obs <- pollResult view
    check ("retired observation "++mode) (case obs of
      NeedsInput h -> mode `elem` ["normal","slow"] && phase h==Terminated ClosedScope
      Finished h (Failed why (Just _)) -> phase h==Terminated why && case mode of
        "kill" -> why==Interrupted
        "close" -> why==ClosedScope
        "expiry" -> why==Deadline
        _ -> why==ReconnectRequired
      _ -> False)
  -- A method can have two independent faults on a reverse POST.
  forM_ ["empty","status200","short","release","double","deadline","release-deadline","ack404","ack404-release"] $ \(mode::String) -> do
    hits <- newIORef 0
    service <- Author.service November2025 Http 0 "Region" hits
    let bridge _ f = do
          Response code hs b <- S.exchange service f
          let entity respond = do
                _ <- respond (object ["id".=(91::Int),"result".=object [],"jsonrpc".=String "2.0"])
                pure (Right b)
              post _ = do
                let expired=mode `elem` ["ack404","ack404-release"]
                when expired (S.expireSession service)
                let readAck = do
                      when (mode=="deadline") (threadDelay 1000000)
                      pure (if mode `elem` ["short","double"] then Left ShortBody else Right B.empty)
                    release = do
                      when (mode=="release-deadline") (threadDelay 1000000)
                      when (mode `elem` ["double","release","ack404-release"]) (fail "child release")
                pure (ControlPost (if expired then 404 else if mode=="status200" then 200 else 202) [] readAck release)
          pure (if is "tools/call" f then Interactive code hs entity post (pure ()) else Incoming code hs (pure (Right b)) (pure ()))
    link <- httpConnection November2025 bridge (pure ()) (pure ())
    ((h,answer),clean) <- withClient ((cfg November2025){releaseGraceUs=2000000}) link $ \client -> do
      Done h result <- start client 250 "north"
      pure (h,tag result)
    let History _ _ rows=h
    [r] <- pure (filter ((==Invoke) . purpose) rows)
    [child] <- pure (controls r)
    n <- readIORef hits
    print (mode,answer,phase h,status r,bodyIssue r,recovery r,child,show clean,n)
    check "preserve ping identity" (pingId child==Number 91)
    when (mode=="status200") (check "require reverse 202" (answer=="InvalidEnvelope"))
    check ("separate control observations "++mode) (postIssued child && case mode of
      "deadline" -> postAbort child==Just Deadline && acknowledgement child==Nothing && postRelease child==Just Released
      "release-deadline" -> postAbort child==Just Deadline && postRelease child==Just ReleaseDeadline && acknowledgement child==Just (Right ())
      "short" -> postCause child==Just IncompleteBody && postRelease child==Just Released
      "double" -> acknowledgement child==Just (Left IncompleteBody) && postCause child==Just IncompleteBody && postRelease child==Just ReleaseFailed
      "release" -> acknowledgement child==Just (Right ()) && postRelease child==Just ReleaseFailed
      "ack404" -> postCause child==Just SessionExpired && recovery r==Just Recovered
      "ack404-release" -> postCause child==Just SessionExpired && postRelease child==Just ReleaseFailed && recovery r==Just (RecoveryFailed ReleaseFailure)
      "status200" -> acknowledgement child==Just (Left InvalidEnvelope)
      _ -> acknowledgement child==Just (Right ()) && postRelease child==Just Released)
  forM_ [0,450000] $ \delay -> do
    hits <- newIORef 0
    svc <- Author.service November2025 Http 0 "Region" hits
    first <- newIORef True
    let sample = do
          initial <- atomicModifyIORef' first (\b->(False,b))
          when initial (threadDelay delay)
          millis
        bridge f = do
          r <- S.exchange svc f
          if call f then S.expireSession svc >> pure (Response 404 [] B.empty) else pure r
    link <- fixture bridge
    end <- deadlineAfter 750
    ((),Clean) <- withClient ((defaults November2025 Http sample){sampleGraceUs=1000000}) link $ \client -> do
      Done (History _ _ rows) (Failed SessionExpired _) <- start client end "north"
      remaining <- (end-) <$> millis
      let tasks=[v | row <- rows, Just v <- [recovery row]]
      print ("real clock"::String,delay,remaining,map purpose rows,tasks)
      count <- readIORef hits
      check "November maintenance has one clock origin" (tasks==[Recovered] && count==1)
      unless (remaining>100) (fail "inconclusive scheduling delay")
    pure ()
  -- Hold the body until the controller signals stop or changes its clock.
  forM_ ["active","stop","rotate","late","equal","issued"] $ \(mode::String) -> do
    hits <- newIORef 0
    svc <- Author.service November2025 Http 0 "Region" hits
    entered <- newEmptyMVar
    paused <- newEmptyMVar
    done <- newEmptyMVar
    tick <- newIORef 0
    stopped <- newIORef False
    posts <- newIORef []
    ctx <- newContext
    let bridge _ f = do
          Response code hs b <- S.exchange svc f
          let readBody respond = do
                when (mode/="issued") (putMVar entered () >> takeMVar paused)
                _ <- respond (object ["id".=(18::Int),"result".=object [],"jsonrpc".=String "2.0"])
                pure (Right b)
              post _ = do
                closed <- readIORef stopped
                at <- readIORef tick
                modifyIORef' posts ((closed,at):)
                when (mode=="issued") (putMVar entered () >> takeMVar paused)
                pure (ControlPost 202 [] (pure (Right B.empty)) (pure ()))
          pure (if is "tools/call" f then Interactive code hs readBody post (pure ()) else Incoming code hs (pure (Right b)) (pure ()))
        stop = writeIORef stopped True >> when (mode `elem` ["stop","issued"]) (putMVar paused ())
    link <- httpConnection November2025 bridge stop (pure ())
    ((),settled) <- withClient ((cfg November2025){context=ctx,now=readIORef tick}) link $ \client -> do
      let action = do
            Done h d <- start client 3000 "north"
            pure (tag d,controls (lastRow h))
      _ <- forkFinally action (putMVar done)
      takeMVar entered
      when (mode=="equal") (writeIORef tick 3000)
      when (mode=="late") (writeIORef tick 3001)
      when (mode=="rotate") (rotate ctx)
      when (mode `notElem` ["stop","issued"]) (putMVar paused () >> void (readMVar done))
    result <- readMVar done
    observed <- readIORef posts
    print ("reverse after gate"::String,mode,observed,result,show settled)

    Right (_,[child]) <- pure result
    let expected = case mode of
          "stop" -> Just ClosedScope
          "rotate" -> Just ContextChanged
          "late" -> Just Deadline
          "equal" -> Just Deadline
          _ -> Nothing
    check ("reverse admission "++mode) (observed==(if expected==Nothing then [(False,0)] else []) &&
      postIssued child==(expected==Nothing) && postCause child==expected && pingId child==Number 18)

  -- Cross child disposition with finalizer behavior, retaining each fact after worker loss.
  forM_ ["empty","short","nonempty","expired"] $ \(body::String) ->
    forM_ ["ok","throw","timeout","kill"] $ \(retirement::String) -> do
      hits <- newIORef 0
      svc <- Author.service November2025 Http 0 "Region" hits
      entered <- newEmptyMVar
      paused <- newEmptyMVar
      let bridge _ f = do
            Response code hs b <- S.exchange svc f
            let entity respond = do
                  _ <- respond (object ["id".=(91::Int),"result".=object [],"jsonrpc".=String "2.0"])
                  pure (Right b)
                post _ = do
                  when (body=="expired") (S.expireSession svc)
                  let contents = case body of
                        "short" -> Left ShortBody
                        "nonempty" -> Right "x"
                        _ -> Right B.empty
                      release = case retirement of
                        "throw" -> fail "child release"
                        "timeout" -> threadDelay 500000
                        "kill" -> putMVar entered () >> takeMVar paused
                        _ -> pure ()
                  pure (ControlPost (if body=="expired" then 404 else 202) [] (pure contents) release)
            pure (if call f then Interactive code hs entity post (pure ()) else Incoming code hs (pure (Right b)) (pure ()))
      link <- httpConnection November2025 bridge (pure ()) (pure ())
      let grace = if retirement=="timeout" then 35000 else 2000000
      (view,_) <- withClient ((cfg November2025){releaseGraceUs=grace}) link $ \client -> do
        step <- prepareStep client 3000 spec pln basket
        done <- newEmptyMVar
        worker <- forkFinally (perform step) (putMVar done)
        when (retirement=="kill") (takeMVar entered >> killThread worker)
        result <- takeMVar done
        case result of
          Left err -> do
            Nothing <- stepObserver step >>= pollResult
            check "no result invented before publication" (retirement=="kill" && fromException err==Just ThreadKilled)
          Right _ -> check "child returns" (retirement/="kill")
        stepObserver step
      Just (History _ _ rows) <- callHistory view
      [row] <- pure (filter ((==Invoke) . purpose) rows)
      [child] <- pure (controls row)
      count <- readIORef hits
      let release = case retirement of
            "throw" -> ReleaseFailed
            "timeout" -> ReleaseTimedOut
            "kill" -> ReleaseInterrupted
            _ -> Released
          reason = case body of
            "short" -> Just IncompleteBody
            "nonempty" -> Just InvalidEnvelope
            "expired" -> Just SessionExpired
            _ -> Nothing
          ack = if body=="expired" then Nothing else Just (maybe (Right ()) Left reason)
      check ("child matrix "++body++" "++retirement) (count==1 && postIssued child && status row==Just 200 &&
        acknowledgement child==ack && postCause child==reason && postRelease child==Just release &&
        postAbort child==(if retirement=="kill" then Just Interrupted else Nothing))
