{-# LANGUAGE OverloadedStrings #-}
-- Imports only public library modules and the two application examples.
{-# OPTIONS_GHC -Wno-missing-signatures -Wno-name-shadowing #-}
module Main where
import Scope (cleanScope)
import Control.Concurrent
import Control.Exception
import Control.Monad
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import qualified Data.ByteString.Lazy as L
import Data.Aeson (Value(..),decodeStrict',encode,object,(.=))
import qualified Data.Aeson.KeyMap as K
import Data.IORef
import qualified Data.Text as T
import GHC.Conc (threadStatus,ThreadStatus(..))
import System.Posix.IO (createPipe,fdToHandle)
import System.IO
import System.Timeout
import qualified Hekate.Server.Engine as S
import qualified Hekate.Client.Stdio as D
import Hekate.Client.Engine
import Hekate.Contract (Revision(..),portable)
import qualified Author
import Consumer

record label ok = unless ok (fail label) >> putStrLn ("PASS "++label)
pipe = do (a,b)<-createPipe; (,) <$> fdToHandle a <*> fdToHandle b
key k (Object o) = K.lookup k o
key _ _ = Nothing
req (Frame _ b) = maybe Null id (decodeStrict' b)
is m f = key "method" (req f) == Just (String m)
bytes :: Value -> B.ByteString
bytes = L.toStrict . encode
reply f status x = Response status [] (bytes (object ["jsonrpc".=String "2.0","id".=key "id" (req f), "error".=x]))
failure (Finished _ (Failed e _)) = Just e
failure _ = Nothing
compact (Finished (History _ phase rows) answer) = (phase,[(purpose r,status r,cause r) | r<-rows], case answer of Failed _ (Just _) -> True; _ -> False)
compact _ = error "expected terminal result"
cfg = defaults July2026 Http (pure 0)
old = defaults November2025 Http (pure 0)
run c ms = finish <$> start c ms "north"
good (Finished _ (Accepted 750 _)) = True
good _ = False
waitBlocked tid = do
  state <- threadStatus tid
  case state of ThreadBlocked _ -> pure (); ThreadRunning -> threadDelay 500 >> waitBlocked tid; _ -> fail (show state)

main = do
  hSetBuffering stdout LineBuffering
  counter <- newIORef 0
  svc <- Author.service July2026 Http 0 "Region" counter
  let peer = S.exchange svc
      fresh = Author.service November2025 Http 0 "Unused" counter
  -- Same completed operation and failed disposal, two public entry points.
  let connect = connection July2026 Http (const peer) (pure ()) (fail "cannot dispose")
  link <- connect
  (observed,DisposalFailed) <- withClient cfg link (\c -> run c 3000)
  first <- readIORef counter
  record "report preserves price when disposal fails" (good observed && first==1)
  link2 <- connect
  Right spec <- pure quote
  Right qty <- pure (portable 3)
  (answer,DisposalFailed) <- callOnce cfg link2 3000 spec pln (Basket "north" qty)
  second <- readIORef counter
  record "one-shot preserves the completed result after a real effect" (second==2 && good answer)
  forM_ [False,True] $ \raise -> do
    finishDispose <- newEmptyMVar
    entered <- newEmptyMVar
    retired <- newEmptyMVar
    con <- connection July2026 Http (const peer) (pure ()) (putMVar entered () >> readMVar finishDispose >> putMVar retired ())
    let ticket = completion con
    Nothing <- pollCompletion ticket
    value <- try (withClient (cfg {closeGraceUs=20000}) con (\_ -> if raise then fail "primary" else pure ())) :: IO (Either IOError ((),Cleanup))
    takeMVar entered
    outside <- isEmptyMVar retired
    Nothing <- pollCompletion ticket
    watcher <- forkIO (void (awaitCompletion ticket))
    waitBlocked watcher
    killThread watcher
    putMVar finishDispose ()
    readMVar retired
    Clean <- awaitCompletion ticket
    Just Clean <- pollCompletion ticket
    case value of
      Right ((),ticket@Pending{}) -> do Clean <- awaitCleanup ticket; record "normal close returned a join ticket" (outside && not raise)
      Left e -> record "exceptional close preserves primary error and observable completion" (outside && raise && show e=="user error (primary)")
      _ -> fail (show value)
  -- An adapter control write fails while cleaning up external interruption.
  forM_ [(b,t) | b <- [False,True], t <- [False,True]] $ \(broken,expire) -> do
    (input,up) <- pipe
    (down,output) <- pipe
    (link3,monitor) <- D.stdioObserved July2026 input output
    cleanScope (defaults July2026 Stdio (pure 0)) link3 $ \c -> do
      done <- newEmptyMVar
      invocation <- newRun c
      worker <- forkFinally (finish <$> invoke invocation (if expire then 300 else 5000) spec pln (Basket "north" qty)) (putMVar done)
      line <- C.hGetLine down
      unless ("server/discover" `B.isInfixOf` line) (fail "no discovery")
      waitBlocked worker
      when broken (hClose down)
      unless expire (killThread worker)
      result <- takeMVar done
      print (broken,either show (show . compact) result)
      fault <- D.controlFailure monitor
      History _ phase [row] <- history invocation
      let primary = case result of
            Left e -> not expire && fromException e==Just ThreadKilled && phase==Terminated Interrupted
            Right a -> expire && failure a==Just Deadline && phase==Terminated Deadline
      record ("primary and settled receipt "++show (broken,expire))
        (primary && evidence row==PossiblyIssued && not (pending row) && cause row==Just (if expire then Deadline else Interrupted))
      if broken then record "failed cancellation observed separately" (fault==Just D.ControlWriteFailed)
        else do
          cancelled <- C.hGetLine down
          record "working cancellation emitted" (fault==Nothing && B.isInfixOf "notifications/cancelled" cancelled)
    mapM_ (\h -> void (try (hClose h) :: IO (Either IOError ()))) [input,up,down,output]
  -- A reader can finish at EOF while the writer remains independently alive.
  (input,up) <- pipe
  (down,output) <- pipe
  entered <- newEmptyMVar
  release <- newEmptyMVar
  (conn,readerMonitor) <- D.stdioObserved November2025 input output
  let pause p = when (p==Ready) (putMVar entered () >> takeMVar release)
  cleanScope ((defaults November2025 Stdio (pure 0)) {beforeIssue=pause}) conn $ \client -> do
    done <- newEmptyMVar
    _ <- forkFinally (run client 5000) (putMVar done)
    hello <- C.hGetLine down
    Just v <- pure (decodeStrict' hello)
    C.hPutStrLn up (bytes (object ["jsonrpc".=String "2.0","id".=key "id" v,"result".=object ["protocolVersion".=String "2025-11-25","capabilities".=object ["tools".=object []],"serverInfo".=object ["name".=String "demo","version".=String "1"]]]))
    hFlush up
    takeMVar entered
    hClose up
    D.awaitReader readerMonitor
    putMVar release ()
    Right answer <- takeMVar done
    got <- timeout 150000 (C.hGetLine down)
    print (got,compact answer)
    let (_,events,_) = compact answer
    record "reverse EOF bars the November notification and subsequent list" (got==Nothing && failure answer==Just TransportLost && map (\(k,_,_)->k) events==[Handshake,Ready])
  mapM_ hClose [input,down,output]
  -- Recovery should not overwrite an already received error.
  forM_ ["healthy","invalid","timeout","oversize","budget","late","empty","readiness"] $ \mode -> do
    clock <- newIORef 0
    target <- fresh
    again <- newIORef False
    let bridge frame
          | is "tools/call" frame = do
              prior <- atomicModifyIORef' again (\k->(True,k))
              if prior then S.exchange target frame else do
                S.expireSession target
                when (mode=="late") (writeIORef clock 401)
                if mode=="empty" then pure (Response 404 [] B.empty) else pure (reply frame 404 (object ["code".=(-32601::Int),"message".=String "original","data".=String (if mode=="oversize" then T.replicate 3000 "z" else "keep")]))
          | is "initialize" frame = do
              recovery <- readIORef again
              if not recovery then S.exchange target frame else case mode of
                "invalid" -> pure (Response 200 [] (bytes (object ["jsonrpc".=String "2.0","id".=key "id" (req frame),"result".=object []])))
                "timeout" -> threadDelay 1500000 >> S.exchange target frame
                _ -> S.exchange target frame
          | is "notifications/initialized" frame && mode=="readiness" = do
              secondReady <- readIORef again
              if secondReady then pure (Response 409 [] B.empty) else S.exchange target frame
          | otherwise = S.exchange target frame
    link4 <- fixture bridge
    cleanScope (old {now=readIORef clock,byteLimit=2048,maxAttempts=if mode=="budget" then 4 else 16}) link4 $ \c -> do
      a <- run c 400
      b <- run c 3000
      print (mode,compact a,compact b)
      Finished (History _ _ rows) _ <- pure a
      [orig] <- pure (filter ((==Invoke) . purpose) rows)
      let (_,rs,raw) = compact a
          failed e = recovery orig==Just (RecoveryFailed e) && failure b==Just ReconnectRequired
      record ("session invalidated first, no replay "++mode)
        (failure a==Just SessionExpired && status orig==Just 404 && cause orig==Just SessionExpired &&
         length [() | (Invoke,_,_) <- rs]==1 && case mode of
           "healthy" -> raw && recovery orig==Just Recovered && good b
           "invalid" -> raw && failed BadDiscovery
           "timeout" -> raw && failed Deadline
           "readiness" -> raw && failed InvalidEnvelope
           "empty" -> not raw && recovery orig==Just Recovered && good b
           "budget" -> raw && failed Budget
           "late" -> not raw && bodyIssue orig==Just Late && failed Deadline
           _ -> not raw && bodyIssue orig==Just Budget && recovery orig==Just Recovered && good b)
  endpoint <- fresh
  parked <- newEmptyMVar
  let failCall frame
        | is "tools/call" frame = S.expireSession endpoint >>
            pure (reply frame 404 (object ["code".=(-32601::Int),"message".=String "expired","data".=String "original"]))
        | otherwise = S.exchange endpoint frame
      pauseRecover why = when (why==Recover) (putMVar parked () >> threadDelay 5000000)
  interrupted <- fixture failCall
  cleanScope (old {beforeIssue=pauseRecover}) interrupted $ \c -> do
    op <- newRun c
    done <- newEmptyMVar
    worker <- forkFinally (invoke op 5000 spec pln (Basket "north" qty)) (putMVar done)
    takeMVar parked
    killThread worker
    Left err <- takeMVar done
    History _ phase rows <- history op
    Just raw <- sessionError op
    later <- run c 3000
    record "interrupted recovery preserves the original error on Run"
      (fromException err==Just ThreadKilled && phase==Terminated SessionExpired &&
       key "data" raw==Just (String "original") && recovery (last rows)==Just (RecoveryFailed Interrupted)
       && failure later==Just ReconnectRequired)
  ticks <- newIORef 0
  (capped,_) <- Author.serviceWithClock (readIORef ticks) 50 July2026 Http 0 "Region" counter
  link5 <- fixture (S.exchange capped)
  cleanScope cfg link5 $ \c -> do
    replicateM_ 16 $ do
      Waiting _ k <- start c 3000 "wait"
      Done _ (Failed Declined _) <- resume k False
      pure ()
    Done _ (Refused r) <- start c 3000 "wait"
    freshCall <- run c 3000
    record "live declined reservations remain bounded" (good freshCall && "No reservation slots" `B.isInfixOf` bytes r)
    writeIORef ticks 50
    -- Fill the pool with abandoned one-shot observations as well.
    replicateM_ 16 $ do
      NeedsInput _ <- finish <$> start c 3000 "wait"
      pure ()
    Done _ (Refused _) <- start c 3000 "wait"
    writeIORef ticks 100
    Waiting _ stale <- start c 3000 "wait"
    writeIORef ticks 125
    Waiting _ live <- start c 3000 "wait"
    writeIORef ticks 150
    Done _ (Refused _) <- resume stale True
    Done _ (Accepted 750 _) <- resume live True
    record "expired reservations reclaimed, younger entries remain usable" True
  -- A valid request whose complete result is too large may already have run.
  -- A request lacking room even for a correlated fault must fail earlier.
  framed <- fresh
  let sendFrame headers v = S.exchange framed (Frame headers (bytes v))
      request rid method params = object ["jsonrpc".=String "2.0","id".=rid,"method".=String method,"params".=params]
      hello = request (Number 1) "initialize" (object ["protocolVersion".=String "2025-11-25",
                "capabilities".=object [],"clientInfo".=object ["name".=String "test","version".=String "1"]])
  Response 200 hs _ <- sendFrame [] hello
  let headers = ("MCP-Protocol-Version","2025-11-25"):hs
  Response 202 _ _ <- sendFrame headers (object ["jsonrpc".=String "2.0","method".=String "notifications/initialized"])
  before <- readIORef counter
  let ident = String (T.replicate 65461 "a")
  Response 413 _ denied <- sendFrame headers (request ident "ping" (object []))
  atDenial <- readIORef counter
  let command i = request i "tools/call" (object ["name".=String "shop.quote",
                    "arguments".=object ["units".=(3::Int),"region".=String "north"]])
      exact = String (T.replicate (65536-B.length (bytes (command (String "")))) "a")
  Response 500 _ encoded <- sendFrame headers (command exact)
  after <- readIORef counter
  Just decoded <- pure (decodeStrict' encoded)
  record "HTTP bound covers the final correlated fault and preserves effect count"
    (B.null denied && before==atDenial && after==before+1 && B.length encoded<=65536 &&
     key "id" decoded==Just exact && (key "error" decoded >>= key "code")==Just (Number (-32603)))
  -- A valid input-required response may be smaller than the next request.
  let token = T.replicate 1800 "t"
      interactFrame frame | is "tools/call" frame = pure (Response 200 [] (bytes (object
            ["jsonrpc".=String "2.0","id".=key "id" (req frame),"result".=object ["resultType".=String "input_required","requestState".=token]])))
                          | otherwise = peer frame
  link6 <- fixture interactFrame
  cleanScope (cfg {byteLimit=2048}) link6 $ \c -> do
    a <- finish <$> start c 3000 "north"
    record "unfunded continuation rejected before extra list" (case a of Finished (History _ _ rs) (Failed Unfunded (Just _)) -> map purpose rs==[Discover,List,Invoke]; _ -> False)
  putStrLn "public consumer checks complete"
