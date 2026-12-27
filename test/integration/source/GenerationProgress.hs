{-# LANGUAGE OverloadedStrings #-}
{-# OPTIONS_GHC -Wno-missing-signatures -Wno-name-shadowing -Wno-type-defaults #-}
module Main where
import Control.Concurrent
import System.Timeout (timeout)
import Control.Monad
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
  Right price <- pure (portable 250)
  let original=Terms "v1" "item" price "PLN"
      basket=Basket "north" three

      waitBasket=Basket "wait" three
  -- Rotate during the finalizer, before any permit was published.
  forM_ [False,True] $ \change -> do
    ctx <- newContext
    hits <- newIORef 0
    svc <- Author.service July2026 Http 0 "Region" hits
    let bridge _ f = do
          Response code hs b <- S.exchange svc f
          pure (Incoming code hs (pure (Right b)) (when (call f && change) (rotate ctx)))
    link <- httpConnection July2026 bridge (pure ()) (pure ())
    ((),Clean) <- withClient ((cfg July2026){context=ctx}) link $ \client -> do
      step <- prepareStep client 3000 spec pln waitBasket
      result <- perform step
      view <- stepObserver step
      Just seen <- pollResult view
      check "observer generation zero" (generationOf view==0)
      check "same published result after rotation" (seen==result)
      if change then do
        Finished h (Failed ContextChanged (Just _)) <- pure result
        Nothing <- claimNext step
        count <- readIORef hits
        check "rotation before permit" (phase h==Terminated ContextChanged && count==0)
      else do
        NeedsInput h <- pure result
        Just k <- claimNext step
        Done _ (Accepted 750 _) <- continueStep k
        count <- readIORef hits
        check "unchanged context permits one follow-up" (phase h==Awaiting 1 && count==1)
    pure ()
  -- Local refusal and follow-up loss using the public example, kept in scope.
  forM_ ["refuse","lost","lost-release","normal"] $ \(mode::String) -> do
    hits <- newIORef 0
    svc <- Q.publish original hits
    lists <- newIORef (0::Int)
    let bridge _ f = do
          n <- if is "tools/list" f then atomicModifyIORef' lists (\i->(i+1,i+1)) else pure 0
          if n==2 && mode=="lost" then fail "lost list" else do
            Response code hs b <- S.exchange svc f
            let broken=n==2 && mode=="lost-release"
            pure (Incoming code hs (if broken then fail "reader" else pure (Right b)) (when broken (fail "release")))
    link <- httpConnection July2026 bridge (pure ()) (pure ())
    ((),closed) <- withClient (cfg July2026) link $ \c -> do
      Right p <- Q.propose c 3000 original basket
      Q.ReviewReady <- Q.submit p (grant p)
      Just k <- Q.takeReview p
      d <- if mode=="refuse" then Q.refuse k else Q.submit k (grant k)
      let msg=case d of
            Q.Aborted _ e -> "Aborted "++show e
            Q.Settled _ o -> "Settled "++tag o
            Q.Rejected e -> "Rejected "++show e
            _ -> "unexpected"
      Q.Rejected retry <- Q.submit k (grant k)
      view <- Q.watch k
      Just h <- callHistory view
      observed <- pollResult view
      n <- readIORef hits
      print ("purchase",mode,msg,retry,phase h,observed==Nothing,n)
      check ("purchase terminal "++mode) (retry==AlreadyUsed && case (mode,d,observed) of
        ("refuse",Q.Rejected Declined,Just (Finished _ (Failed Declined _))) -> phase h==Terminated Declined && n==0
        ("lost",Q.Aborted _ TransportLost,Just (Finished _ (Failed Abandoned _))) -> phase h==Terminated Abandoned && n==0
        ("lost-release",Q.Settled _ (Failed BodyLost _),Just (Finished _ (Failed BodyLost _))) -> phase h==Terminated BodyLost && n==0
        ("normal",Q.Settled _ (Accepted 750 _),Just (Finished _ (Accepted 750 _))) -> phase h==Complete && n==1
        _ -> False)
    print ("purchase cleanup",mode,show closed)
  -- A generic retryable preflight that loses the exchange during cleanup.
  forM_ [False,True] $ \poison -> do
    hits <- newIORef 0
    lists <- newIORef (0::Int)
    svc <- Author.service July2026 Http 0 "Region" hits
    let bridge _ f = do
          count <- if is "tools/list" f then atomicModifyIORef' lists (\i->(i+1,i+1)) else pure 0
          Response code hs b <- S.exchange svc f
          pure (Incoming code hs (if count==2 then fail "no body" else pure (Right b)) (when (count==2 && poison) (fail "release")))
    link <- httpConnection July2026 bridge (pure ()) (pure ())
    ((),_) <- withClient (cfg July2026) link $ \c -> do
      Waiting _ k <- start c 3000 "wait"
      Done h d <- continueStep k
      seen <- nextObserver k >>= pollResult
      Done h2 d2 <- continueStep k
      check ("body loss terminal "++show poison) (phase h==Terminated BodyLost && phase h2==phase h && seen/=Nothing &&
        tag d=="BodyLost" && tag d2==(if poison then "ReconnectRequired" else "AlreadyUsed"))
      print ("generic preflight",poison,tag d,phase h,seen==Nothing,tag d2,phase h2)
    pure ()
  -- Fifteen abandoned reservations and one unclaimed review fill the service.
  do
    hits <- newIORef 0
    tick <- newIORef 0
    svc <- Q.publishWithClock (readIORef tick) 100 Http Q.Ask original hits
    link <- fixture (S.exchange svc)
    ((),Clean) <- withClient (cfg July2026) link $ \c -> do
      let begin = do
            Right p <- Q.propose c 3000 original basket
            Q.ReviewReady <- Q.submit p (grant p)
            Just k <- Q.takeReview p
            pure k
      expired <- begin
      replicateM_ 15 $ do
        k <- begin
        Q.Rejected Declined <- Q.refuse k
        pure ()
      writeIORef tick 99
      Right p <- Q.propose c 3000 original basket
      Q.Settled _ (Refused _) <- Q.submit p (grant p)
      writeIORef tick 100
      live <- begin
      Q.Settled _ (Refused _) <- Q.submit expired (grant expired)
      writeIORef tick 199
      Q.Settled _ (Accepted 750 _) <- Q.submit live (grant live)
      count <- readIORef hits
      check "abandoned capacity reclaimed at equality and live review preserved" (count==1)
    pure ()
  -- Repeat the original sixteen ordinary declines on one live seller.
  do
    hits <- newIORef 0
    tick <- newIORef 0
    svc <- Q.publishWithClock (readIORef tick) 100 Http Q.Ask original hits
    link <- fixture (S.exchange svc)
    ((),Clean) <- withClient (cfg July2026) link $ \c -> do
      let place = do
            Right p <- Q.propose c 3000 original basket
            Q.ReviewReady <- Q.submit p (grant p)
            Just k <- Q.takeReview p
            pure k
      replicateM_ 16 (place >>= Q.refuse >>= \d -> case d of
        Q.Rejected Declined -> pure ()
        _ -> fail "decline")
      writeIORef tick 100
      k <- place
      Q.Settled _ (Accepted 750 _) <- Q.submit k (grant k)
      count <- readIORef hits
      check "sixteen local declines recover without restart" (count==1)
    pure ()
  -- A caller timeout 30 times shorter than either library allowance.
  forM_ ["external","grace","kill"] $ \(mode::String) -> do
    hits <- newIORef 0
    svc <- Author.service July2026 Http 0 "Region" hits
    entered <- newEmptyMVar
    paused <- newEmptyMVar
    let bridge _ f = do
          Response code hs b <- S.exchange svc f
          pure (Incoming code hs (pure (Right b)) (when (call f) (putMVar entered () >> takeMVar paused)))
    link <- httpConnection July2026 bridge (pure ()) (pure ())
    (view,closed) <- withClient ((cfg July2026){releaseGraceUs=if mode=="grace" then 60000 else 3000000}) link $ \c -> do
      step <- prepareStep c 3000 spec pln basket
      done <- newEmptyMVar
      worker <- forkFinally (timeout 100000 (perform step)) (putMVar done)
      takeMVar entered
      when (mode=="kill") (killThread worker)
      x <- takeMVar done
      print ("worker",mode,either show (maybe "outer timeout" (const "returned")) x)
      stepObserver step
    Just (Finished h d) <- pollResult view
    print ("release classification",mode,phase h,tag d,exchangeRelease (lastRow h),show closed)
    check ("caller timer "++mode) (exchangeRelease (lastRow h)==Just (if mode=="grace" then ReleaseTimedOut else ReleaseInterrupted))
  -- Hold an unrelated operation. A rejected first submission has no actual dispatch.
  do
    hits <- newIORef 0
    entered <- newEmptyMVar
    paused <- newEmptyMVar
    svc <- Q.publish original hits
    link <- fixture (\f -> when (is "server/discover" f) (putMVar entered () >> takeMVar paused) >> S.exchange svc f)
    ((),Clean) <- withClient (cfg July2026) link $ \c -> do
      Right p <- Q.propose c 3000 original basket
      done <- newEmptyMVar
      _ <- forkFinally (start c 3000 "north") (putMVar done)
      takeMVar entered
      Q.Aborted h Busy <- Q.submit p (grant p)
      putMVar paused ()
      void (takeMVar done)
      Q.Rejected retry <- Q.submit p (grant p)
      Just (Finished _ (Failed Abandoned _)) <- Q.watch p >>= pollResult
      check "busy ends purchase without issue" (phase h==Terminated Abandoned && retry==AlreadyUsed && effectEvidence h==NotIssued)
    pure ()
  -- The only difference between runs is the spellings of the tariff and input.
  forM_ ["north","north "," north","north  east"] $ \place -> do
    hits <- newIORef 0
    svc <- Q.publish original hits
    link <- fixture (S.exchange svc)
    ((),Clean) <- withClient (cfg July2026) link $ \c -> do
      Right p <- Q.propose c 3000 original (Basket place three)
      Q.ReviewReady <- Q.submit p (grant p)
      Just k <- Q.takeReview p
      Q.Settled _ d <- Q.submit k (grant k)
      check ("agreed area "++show place) (tag d=="accepted 750")
      print ("exact area",place,tag d)
    pure ()

  -- Is Deadline generated by this operation or only by the caller?
  forM_ ["caller","own","kill","grace"] $ \(mode::String) -> do
    hits <- newIORef 0
    svc <- Author.service November2025 Http 0 "Region" hits
    entered <- newEmptyMVar
    paused <- newEmptyMVar
    let bridge _ f = do
          Response code hs b <- S.exchange svc f
          let reader respond = do
                _ <- respond (object ["id".=(91::Int),"result".=object [],"jsonrpc".=String "2.0"])
                pure (Right b)
              post _=pure (ControlPost 202 [] (pure (Right B.empty)) (putMVar entered () >> takeMVar paused))
          pure (if call f then Interactive code hs reader post (pure ()) else Incoming code hs (pure (Right b)) (pure ()))
    link <- httpConnection November2025 bridge (pure ()) (pure ())
    (view,clean) <- withClient ((cfg November2025){releaseGraceUs=if mode=="grace" then 60000 else 3000000}) link $ \client -> do
      step <- prepareStep client (if mode=="own" then 200 else 3000) spec pln basket
      done <- newEmptyMVar
      worker <- forkFinally (timeout (if mode=="caller" then 200000 else 2000000) (perform step)) (putMVar done)
      takeMVar entered
      when (mode=="kill") (killThread worker)
      value <- takeMVar done
      print ("child worker",mode,either show (maybe "caller timeout" (const "returned")) value)
      stepObserver step
    Just h <- callHistory view
    let r=lastRow h
    [child] <- pure (controls r)
    print ("child",mode,phase h,cause r,bodyIssue r,postAbort child,postRelease child,show clean)
    let reason=if mode=="own" then Deadline else Interrupted
    if mode=="grace" then
      check "child grace preserves acknowledgement" (postAbort child==Nothing && acknowledgement child==Just (Right ()) &&
        postRelease child==Just ReleaseTimedOut && phase h==Terminated ReleaseFailure)
    else check ("owned timer "++mode) (phase h==Terminated reason && cause r==Just reason && bodyIssue r==Just reason &&
      postAbort child==Just reason && acknowledgement child==Just (Right ()) &&
      postRelease child==Just (if mode=="own" then ReleaseDeadline else ReleaseInterrupted))
  -- A continuation has been committed but the worker exits before handing it to the UI.
  do
    hits <- newIORef 0
    svc <- Author.service July2026 Http 0 "Region" hits
    link <- fixture (S.exchange svc)
    ((),Clean) <- withClient (cfg July2026) link $ \c -> do
      step <- prepareStep c 3000 spec pln waitBasket
      ready <- newEmptyMVar
      handoff <- newEmptyMVar
      done <- newEmptyMVar
      worker <- forkFinally (do
        NeedsInput _ <- perform step
        putMVar ready ()
        _ <- takeMVar handoff
        pure ()) (putMVar done)
      takeMVar ready
      killThread worker
      Left _ <- takeMVar done
      Just (NeedsInput h) <- stepObserver step >>= pollResult
      Finished _ (Failed AlreadyUsed _) <- perform step
      results <- newEmptyMVar
      replicateM_ 2 (forkIO (claimNext step >>= putMVar results))
      [k] <- filterJust <$> replicateM 2 (takeMVar results)
      Done _ (Accepted 750 _) <- continueStep k
      count <- readIORef hits
      check "worker handoff retained and claimable once" (phase h==Awaiting 1 && count==1)
    pure ()
  -- Losing a callback after claiming locally retires the unissued generation.
  do
    hits <- newIORef 0
    svc <- Author.service July2026 Http 0 "Region" hits
    link <- fixture (S.exchange svc)
    ((),Clean) <- withClient (cfg July2026) link $ \c -> do
      step <- prepareStep c 3000 spec pln waitBasket
      NeedsInput _ <- perform step
      ready <- newEmptyMVar
      pause <- newEmptyMVar
      done <- newEmptyMVar
      tid <- forkFinally (withNext step (\k -> nextObserver k >>= putMVar ready >> takeMVar pause)) (putMVar done)
      view <- takeMVar ready
      killThread tid
      Left _ <- takeMVar done
      Just (Finished h (Failed Abandoned _)) <- pollResult view
      count <- readIORef hits
      check "interrupting owner callback abandons waiting generation" (phase h==Terminated Abandoned && count==0)
    pure ()
  -- Normal callback return without a decision closes it too.
  do
    hits <- newIORef 0
    svc <- Q.publish original hits
    link <- fixture (S.exchange svc)
    ((),Clean) <- withClient (cfg July2026) link $ \c -> do
      Right p <- Q.propose c 3000 original basket
      Q.ReviewReady <- Q.submit p (grant p)
      Just view <- Q.withReview p Q.watch
      Just (Finished h (Failed Abandoned _)) <- pollResult view
      Nothing <- Q.takeReview p
      count <- readIORef hits
      check "unused scoped review is visibly abandoned" (phase h==Terminated Abandoned && count==0)
    pure ()
  -- Both contenders own the same key. Exactly one decision may win.
  do
    hits <- newIORef 0
    svc <- Q.publishWith Http Q.Immediate original hits
    link <- fixture (S.exchange svc)
    ((),Clean) <- withClient (cfg July2026) link $ \c -> do
      replicateM_ 12 $ do
        Right p <- Q.propose c 3000 original basket
        before <- readIORef hits
        gate <- newEmptyMVar
        answers <- newEmptyMVar
        forM_ [Q.submit p (grant p),Q.refuse p] $ \action ->
          forkIO (readMVar gate >> action >>= putMVar answers)
        putMVar gate ()
        ds <- replicateM 2 (takeMVar answers)
        Just (Finished h d) <- Q.watch p >>= pollResult
        after <- readIORef hits
        unless (length [()| Q.Rejected AlreadyUsed <- ds]==1 && case d of
          Accepted 750 _ -> phase h==Complete && after==before+1 && length [()| Q.Settled _ (Accepted 750 _) <- ds]==1
          Failed Declined _ -> phase h==Terminated Declined && after==before && length [()| Q.Rejected Declined <- ds]==1
          _ -> False) (fail "consent race")
      check "submit and refuse have one winner" True
    pure ()
  -- Spend consent, then cancel while the very first issue is withheld.
  do
    gate <- newEmptyMVar
    paused <- newEmptyMVar
    done <- newEmptyMVar
    link <- fixture (\_ -> fail "no dispatch")
    ((),Clean) <- withClient ((cfg July2026){beforeIssue= \_ -> putMVar gate () >> readMVar paused}) link $ \c -> do
      Right p <- Q.propose c 3000 original basket
      worker <- forkFinally (Q.submit p (grant p)) (putMVar done)
      takeMVar gate
      killThread worker
      Left _ <- takeMVar done
      Q.Rejected AlreadyUsed <- Q.submit p (grant p)
      Just (History _ end rows) <- Q.watch p >>= callHistory
      check "spent consent interrupted before first issue" (end==Terminated Interrupted && null rows)
    pure ()
  -- No invalid standard header source can reach validation or the handler.
  forM_ ["tools/call","resources/read","prompts/get"] $ \method ->
    forM_ [Nothing,Just (Bool False),Just (String "other")] $ \source -> do
      hits <- newIORef 0
      admissions <- newIORef (0::Int)
      svc <- Author.service July2026 Http 0 "Region" hits
      let meta=object ["io.modelcontextprotocol/protocolVersion".=String "2026-07-28",
                       "io.modelcontextprotocol/clientCapabilities".=object []]
          field=if method=="resources/read" then "uri" else "name"
          params=object (["_meta".=meta,"arguments".=object ["units".=(3::Int),"region".=String "north"]]++maybe [] (\v->[field.=v]) source)
          msg=object ["jsonrpc".=String "2.0","id".=(1::Int),"method".=method,"params".=params]
          hs=[("Mcp-Method",method),("MCP-Protocol-Version","2026-07-28"),("Mcp-Name","shop.quote"),("Mcp-Param-Region","north")]
      Response status _ b <- S.onValidated svc (modifyIORef' admissions (+1)) (Frame hs (bytes msg))
      count <- readIORef hits
      entered <- readIORef admissions
      let err = decodeStrict' b >>= key "error" >>= key "code"
      check ("standard name mismatch "++show (method,source)) (status==400 && err==Just (Number (-32020)) && count==0 && entered==0)
  -- The application must never infer a price from a negative tariff.
  do
    Right neg <- pure (portable (-1))
    link <- fixture (\_ -> fail "no dispatch")
    ((),Clean) <- withClient (cfg July2026) link $ \c -> do
      proposal <- Q.propose c 3000 (original {unitPrice=neg}) basket
      check "reject negative tariff" (either (const True) (const False) proposal)
    pure ()
  -- Exercise the server through its public exchange with valid token shapes.
  forM_ [String "progress",Number 18] $ \token -> do
    hits <- newIORef 0
    svc <- Author.service July2026 Http 0 "Region" hits
    let meta=object ["io.modelcontextprotocol/protocolVersion".=String "2026-07-28",
                     "io.modelcontextprotocol/clientCapabilities".=object [],"progressToken".=token]
        params=object ["_meta".=meta,"arguments".=object ["units".=(3::Int),"region".=String "north"],"name".=String "shop.quote"]
        msg=object ["jsonrpc".=String "2.0","id".=(1::Int),"method".=String "tools/call","params".=params]
        hs=[("Mcp-Method","tools/call"),("MCP-Protocol-Version","2026-07-28"),("Mcp-Name","shop.quote"),("Mcp-Param-Region","north")]
    Response status _ _ <- S.exchange svc (Frame hs (bytes msg))
    count <- readIORef hits
    check "text and number progress tokens" (status==200 && count==1)
  where filterJust xs=[x|Just x<-xs]
