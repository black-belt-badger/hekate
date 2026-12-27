{-# LANGUAGE OverloadedStrings #-}
{-# OPTIONS_GHC -Wno-missing-signatures -Wno-name-shadowing #-}
module Main where
import Control.Concurrent
import Control.Exception
import Control.Monad
import Data.Aeson (Value(..),decodeStrict',encode,object,(.=))
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import Data.IORef
import qualified Data.Text as T
import GHC.Clock
import Data.List (sort)
import qualified Hekate.Server.Stdio as D
import qualified System.Posix.IO as P
import System.IO
import System.Timeout
import Hekate.Client.Engine
import Hekate.Contract (Revision(..),portable)
import qualified Hekate.Server.Engine as S
import qualified Author
import Consumer

record label ok = unless ok (fail label) >> putStrLn ("PASS "++label)
key k (Object o) = K.lookup k o
key _ _ = Nothing
req (Frame _ b) = maybe Null id (decodeStrict' b)
is m f = key "method" (req f) == Just (String m)
bytes :: Value -> B.ByteString
bytes = L.toStrict . encode
reply f status x = Response status [] (bytes (object ["jsonrpc".=String "2.0","id".=key "id" (req f),"result".=x]))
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
  count <- newIORef 0
  service <- Author.service July2026 Http 0 "Region" count
  let peer = S.exchange service
      basket = Basket "north" n
  -- Pause a disposer after the one-shot operation has left its callback.
  forM_ [False,True] $ \interrupt -> do
    joined <- newEmptyMVar
    entered <- newEmptyMVar
    done <- newEmptyMVar
    link <- connection July2026 Http (const peer) (pure ()) (putMVar entered () >> readMVar joined)
    let ticket = completion link
    before <- readIORef count
    call <- prepareCall (cfg {closeGraceUs=2000000}) link 2000 spec pln basket
    Nothing <- pollResult (observer call)
    worker <- forkFinally (execute call) (putMVar done)
    takeMVar entered
    Just published <- pollResult (observer call)
    after <- readIORef count
    when interrupt (killThread worker)
    putMVar joined ()
    result <- takeMVar done
    Clean <- awaitCompletion ticket
    print (interrupt,after-before,either show (show . good . fst) result)
    Just retained <- pollResult (observer call)
    record "published result survives cleanup and interrupted join"
      (good published && retained==published && after==before+1 && case result of
        Left err -> interrupt && fromException err==Just ThreadKilled
        Right (a,Clean) -> not interrupt && good a
        _ -> False)
  do
    gate <- newEmptyMVar
    entered <- newEmptyMVar
    done <- newEmptyMVar
    link <- fixture peer
    before <- readIORef count
    let pause why = when (why==Invoke) (putMVar entered () >> takeMVar gate)
    call <- prepareCall (cfg {beforeIssue=pause}) link 2000 spec pln basket
    worker <- forkFinally (execute call) (putMVar done)
    takeMVar entered
    killThread worker
    Left err <- takeMVar done
    Clean <- awaitCompletion (completion link)
    observed <- pollResult (observer call)
    after <- readIORef count
    record "interruption before issue publishes no result"
      (fromException err==Just ThreadKilled && observed==Nothing && before==after)
  -- A real managed context can rotate during a wait for user input.
  -- Re-resolving a changed description is separate from changing context.
  forM_ ["description","context","spacing","revision","malformed"] $ \(changeKind::String) -> do
    svc <- Author.service July2026 Http 0 "Region" count
    ctx <- newContext
    lists <- newIORef (0::Int)
    let change (Object obj) = Object $ case changeKind of
          "revision" -> K.insert "_meta" (object ["example.org/offerRevision".=String "v2"]) obj
          "malformed" -> K.insert "_meta" (object ["example.org/offerRevision".=False]) obj
          "spacing" -> K.insert "description" (String " Total  in PLN minor units ") obj
          _ -> K.insert "description" (String "Revised terms") obj
        change v = v
        exchange f = do
          original@(Response code hs b) <- S.exchange svc f
          if not (is "tools/list" f) then pure original else do
            k <- atomicModifyIORef' lists (\i -> (i+1,i))
            if k==0 then pure original else do
              Just (Object top) <- pure (decodeStrict' b)
              Just (Object result) <- pure (K.lookup "result" top)
              Just (Array tools) <- pure (K.lookup "tools" result)
              let updated=Object (K.insert "tools" (Array (fmap change tools)) result)
              pure (Response code hs (bytes (Object (K.insert "result" updated top))))
    link <- fixture exchange
    before <- readIORef count
    ((),Clean) <- withClient (cfg {context=ctx}) link $ \c -> do
      Waiting _ k <- start c 5000 "wait"
      record "offer visible before confirmation" (offer k == Offer "shop.quote" (Just "Total in PLN minor units") Nothing [])
      when (changeKind=="context") (rotate ctx)
      Done h decision <- resume k True
      after <- readIORef count
      print (changeKind,summary h,after-before)
      pages <- readIORef lists
      record ("approval checks "++changeKind)
        (case decision of
           Accepted 750 _ -> changeKind=="spacing" && after==before+1
           Failed ContextChanged _ -> changeKind=="context" && before==after && pages==1
           Failed OfferChanged (Just _) -> changeKind `elem` ["description","revision"] && before==after && pages==2
           Failed BadPage _ -> changeKind=="malformed" && before==after
           _ -> False)
    pure ()
  -- One-byte difference in the actual mandatory id. No headers or mirrors.
  forM_ [(0,0,1),(2,0,1),(0,3,1),(0,4,1),(0,93,2),(0,94,2)] $ \(warm,pad,width) -> do
    let fits = length (show (warm*4+pad+6)) <= width
    svc <- Author.service July2026 Stdio 0 "Region" count
    enabled <- newIORef False
    let bridge f@(Frame _ b) = do
          active <- readIORef enabled
          if active && is "tools/call" f && (key "params" (req f) >>= key "requestState")==Nothing then do
            let digits = B.length (bytes (maybe Null id (key "id" (req f))))
                extra = B.length (",\"requestState\":\"\""::B.ByteString)
                amount = 2048 - (B.length b - digits + width + extra)
            print (warm,key "id" (req f),B.length b,amount)
            pure (reply f 200 (object ["resultType".=String "input_required","requestState".=T.replicate amount "x"]))
          else S.exchange svc f
    link <- fixture bridge
    ((),Clean) <- withClient ((defaults July2026 Stdio (pure 0)) {byteLimit=2048}) link $ \c -> do
      replicateM_ warm (run c >>= flip unless (fail "warm") . good)
      replicateM_ pad (newRun c)
      writeIORef enabled True
      step <- start c 5000 "north"
      case step of
        Waiting _ k -> do
          Done _ answer <- resume k True
          record "minimum follow-up fits" (fits && case answer of Refused _ -> True; _ -> False)
        Done (History _ _ rows) answer ->
          record "wider minimum refuses unfunded permit before another list"
            (not fits && length rows==3 && case answer of Failed Unfunded (Just _) -> True; _ -> False)
    pure ()
  -- Compare a receipt clock failure after a session-bearing 404 to a healthy clock.
  forM_ [False,True] $ \broken -> do
    target <- Author.service November2025 Http 0 "Unused" count
    failOnce <- newIORef False
    expired <- newIORef False
    let clock = do
          bad <- atomicModifyIORef' failOnce (\b->(False,b))
          if bad then fail "clock unavailable" else pure 0
        bridge f = do
          prior <- readIORef expired
          if not prior && is "tools/call" f then do
            S.expireSession target
            writeIORef expired True
            writeIORef failOnce broken
            pure (Response 404 [] (bytes (object ["jsonrpc".=String "2.0","id".=key "id" (req f),
                "error".=object ["code".=(-32601::Int),"message".=String "expired"]])))
          else S.exchange target f
    link <- fixture bridge
    ((),Clean) <- withClient (legacy {now=clock}) link $ \c -> do
      op <- newRun c
      first <- try (finish <$> invoke op 3000 spec pln basket) :: IO (Either IOError (Once Integer))
      h@(History _ _ rows) <- history op
      original <- sessionError op
      later <- run c
      print (broken,summary h,original,good later)
      [business] <- pure (filter ((==Invoke) . purpose) rows)
      record "404 survives receipt clock failure"
        (if broken then status business==Just 404 && cause business==Just SessionExpired && bodyIssue business==Just ClockFailure &&
            recovery business==Just (RecoveryFailed ClockFailure) && original==Nothing &&
            either (const True) (const False) first && case later of Finished _ (Failed ReconnectRequired _) -> True; _ -> False
         else status business==Just 404 && recovery business==Just Recovered && good later)
    pure ()
  -- Interrupt a receipt sample after head publication, before correlation.
  do
    target <- Author.service November2025 Http 0 "Unused" count
    marked <- newIORef False
    entered <- newEmptyMVar
    paused <- newEmptyMVar
    let bridge f
          | is "tools/call" f = writeIORef marked True >> pure (Response 404 [] B.empty)
          | otherwise = S.exchange target f
        clock = do
          block <- atomicModifyIORef' marked (\v->(False,v))
          when block (putMVar entered () >> takeMVar paused)
          pure 0
    link <- fixture bridge
    ((),Clean) <- withClient (legacy {now=clock}) link $ \c -> do
      op <- newRun c
      done <- newEmptyMVar
      worker <- forkFinally (invoke op 3000 spec pln basket) (putMVar done)
      takeMVar entered
      History _ _ live <- history op
      killThread worker
      Left err <- takeMVar done
      History _ (Terminated SessionExpired) rows <- history op
      Finished _ (Failed ReconnectRequired _) <- run c
      record "head visible while blocked and after cancellation"
        (status (last live)==Just 404 && pending (last live) && fromException err==Just ThreadKilled &&
         status (last rows)==Just 404 && bodyIssue (last rows)==Just Interrupted &&
         recovery (last rows)==Just (RecoveryFailed Interrupted))
    pure ()
  -- Stop failure and ticket controls.
  forM_ [(False,False),(False,True),(True,False),(True,True)] $ \(s,d) -> do
    link <- connection July2026 Http (const peer) (when s (fail "stop")) (when d (fail "dispose"))
    (v,outcome) <- withClient cfg link run
    ticket <- awaitCompletion (completion link)
    print (s,d,show outcome,show ticket)
    polled <- pollCompletion (completion link)
    record "completion observers agree" (show outcome==show ticket && fmap show polled==Just (show outcome))
    record "stop and disposal matrix" (good v && show outcome==
      case (s,d) of (True,True)->"BothFailed"; (True,False)->"StopFailed"; (False,True)->"DisposalFailed"; _->"Clean")
  -- A worker parks before the first timer is armed.
  gate <- newEmptyMVar
  first <- newIORef True
  let clock = do
        wait <- atomicModifyIORef' first (\b->(False,b))
        when wait (takeMVar gate)
        pure 0
  link <- fixture peer
  t <- getMonotonicTimeNSec
  ((),Clean) <- withClient (cfg {now=clock,sampleGraceUs=10000}) link $ \c -> do
    op <- newRun c
    returned <- timeout 200000 (invoke op 25 spec pln basket)
    elapsed <- subtract t <$> getMonotonicTimeNSec
    h <- history op
    print (elapsed `div` 1000000,summary h)
    record "first sample has an independent limit" (case (returned,h) of
      (Just (Done _ (Failed ClockFailure _)),History _ (Terminated ClockFailure) []) -> True
      _ -> False)
    run c >>= record "sampling timeout releases lane" . good
  capacity

-- Hold all eight jobs until the reader has refused the next ID and
-- acknowledged a control barrier after cancellation. No timing assumption.
capacity = do
  let pipe = do
        (r,w) <- P.createPipe
        (,) <$> P.fdToHandle r <*> P.fdToHandle w
  (input,writer) <- pipe
  (reader,output) <- pipe
  started <- newChan
  release <- newEmptyMVar
  done <- newEmptyMVar
  effects <- newIORef []
  let dispatch f = do
        Just ident <- pure (key "id" (req f))
        when (is "tools/call" f) $ do
          writeChan started ident
          readMVar release
          atomicModifyIORef' effects (\xs -> (ident:xs,()))
        pure (reply f 200 (object []))
      send v = B.hPut writer (bytes v <> "\n") >> hFlush writer
      request i m = send (object ["jsonrpc".=String "2.0","id".=(i::Int),"method".=String m,"params".=object []])
      next = do
        Just v <- decodeStrict' <$> B.hGetLine reader
        pure v
  _ <- forkFinally (D.serve input output dispatch) (putMVar done)
  forM_ [1..8] (`request` "tools/call")
  replicateM_ 8 (readChan started)
  request 9 "tools/call"
  busy <- next
  record "only overflow gets busy" (key "id" busy==Just (Number 9) && (key "error" busy >>= key "code")==Just (Number (1001)))
  send (object ["jsonrpc".=String "2.0","method".=String "notifications/cancelled","params".=object ["requestId".=(1::Int)]])
  request 10 "tools/list"
  barrier <- next
  record "reader still handles control traffic" (key "id" barrier==Just (Number 10))
  putMVar release ()
  replies <- replicateM 7 next
  request 11 "tools/call"
  extra <- next
  hClose writer
  takeMVar done >>= either throwIO pure
  actual <- readIORef effects
  let ids = map (Number . fromIntegral) [2..8::Int]
  record "cancel one blocked job then admit new work"
    (sort (map (key "id") replies)==map Just ids && key "id" extra==Just (Number 11) &&
     sort actual==ids++[Number 11])
  mapM_ hClose [input,output,reader]
