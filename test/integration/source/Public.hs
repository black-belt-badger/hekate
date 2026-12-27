{-# LANGUAGE OverloadedStrings #-}
{-# OPTIONS_GHC -Wno-orphans -Wno-name-shadowing -Wno-type-defaults -Wno-missing-signatures #-}
module Main where
import Control.DeepSeq (NFData(..))
import Control.Monad
import Control.Concurrent
import Control.Exception (throwIO,AsyncException(..),fromException)
import Data.Aeson (Value(..),decodeStrict',object,(.=),encode)
import qualified Data.ByteString.Lazy as L
import System.Timeout (timeout)
import qualified Data.Aeson.KeyMap as K
import qualified Data.Aeson.Key as Key
import Data.IORef
import Hekate.Client.Engine
import Hekate.Contract
import qualified Hekate.Server.Engine as S
import Consumer
import qualified QuoteTerms as Q
import System.IO

instance NFData Basket where rnf (Basket a b)=rnf a `seq` rnf b
{-# INLINE method #-}
method (Frame _ b) = case decodeStrict' b of Just (Object v) -> K.lookup "method" v; _ -> Nothing
tag (Accepted a _) = "accepted " ++ show a
tag (Failed why _) = show why
tag (Refused _) = "refused"
summary (History _ p rows)=(p,map purpose rows)
cfg rev = defaults rev Http (pure 0)
main = do
  hSetBuffering stdout LineBuffering
  Right spec <- pure quote
  Right n <- pure (portable 3)
  Right price <- pure (portable 250)
  Right neg <- pure (portable (-1))
  let basket=Basket "north" n
      terms=Q.Terms "v1" "item" price "PLN"
      declaration=object ["contract".=String "one"]
  forM_ ["org.example/quote","org.modelcontextprotocol.api/quote","com.mcp.tools/quote",
         "com.example.mcp/quote","com.example.mcp.dev/quote","org.example/with space",
         "1bad.example/-","org..example/q","org.example/x_"] $ \key -> do
    hits <- newIORef (0::Int)
    -- Reuse the published, independent application records through the Consumer API.
    let check v _ = v==declaration
        handler _ _ = modifyIORef' hits (+1) >> pure (S.Return (Money "PLN" price))
        valid = key `elem` ["org.example/quote","com.example.mcp/quote","com.example.mcp.dev/quote"]
    case vendorKey key of
      Left err -> unless (not valid) (fail (show err))
      Right vendor -> do
        unless valid (fail ("unexpected vendor key "++show key))
        Right svc <- S.prepareCheckedService vendor declaration check Http 0 spec Nothing handler
        let probe f@(Frame _ raw) = do
              when (method f==Just (String "tools/call")) $ do
                let field k (Object v)=K.lookup k v
                    field _ _=Nothing
                    sent=decodeStrict' raw >>= field "params" >>= field "_meta" >>= field (Key.fromText key)
                unless (sent==Just declaration) (fail "emitted vendor key")
              S.exchange svc f
        link <- fixture probe
        ((),Clean) <- withClient (cfg July2026) link $ \c -> do
          step <- prepareChecked (Requirement vendor declaration declaration) c 5000 spec pln basket
          Finished _ out <- perform step
          k <- readIORef hits
          unless (tag out=="accepted 250" && k==1) (fail "vendor dispatch")
          print ("key",key,tag out,k)
        pure ()
  putStrLn "PASS installed vendor key grammar and namespace"
  -- First issue is withheld for a rotated context. A subsequent fresh operation uses that context.
  forM_ [November2025,July2026] $ \rev -> forM_ [False,True] $ \change -> do
    ctx <- newContext
    hits <- newIORef 0
    Right svc <- S.prepare rev Http 0 spec Nothing (\_ _ -> modifyIORef' hits (+1) >> pure (S.Return (Money "PLN" price)))
    sent <- newIORef []
    let bridge f = do
          modifyIORef' sent (method f:)
          S.exchange svc f
    first <- newIORef True
    let before _ = do
          once <- atomicModifyIORef' first (\b->(False,b))
          when (once && change) (rotate ctx)
    link <- fixture bridge
    ((),Clean) <- withClient ((cfg rev){context=ctx,beforeIssue=before}) link $ \c -> do
      op <- prepareStep c 3000 spec pln basket
      Finished a x <- perform op
      initial <- readIORef sent
      Done b y <- start c 3000 "north"
      after <- readIORef sent
      view <- stepObserver op
      unless (tag y=="accepted 250" && (if change then null initial && tag x=="ContextChanged" else tag x=="accepted 250")) (fail "preissue setup")
      print ("preissue",rev,change,generationOf view,summary a,tag x,summary b,tag y,length initial,length after)
    pure ()
  -- Repeated rejection and the observer for an operation that never ran.
  do
    link <- fixture (\_ -> fail "no dispatch")
    (obs,Clean) <- withClient (cfg July2026) link $ \c -> do
      proposed <- Q.propose c 3000 (terms{Q.unitPrice=neg}) basket
      print ("negative price",either (const "rejected") (const "proposed") proposed)
      p <- prepareStep c 3000 spec pln basket
      stepObserver p
    print . ("unused after close",) . fmap summary =<< callHistory obs
  -- With a real November publisher, cancel a handshake before admission, then retry from scratch.
  forM_ [False,True] $ \cancel -> do
    hits <- newIORef (0::Int)
    Right svc <- S.prepare November2025 Http 0 spec Nothing (\_ _ -> modifyIORef' hits (+1) >> pure (S.Return (Money "PLN" price)))
    link <- fixture (S.exchange svc)
    first <- newIORef True
    let before _ = do
          once <- atomicModifyIORef' first (\b->(False,b))
          when (cancel && once) (throwIO ThreadKilled)
    ((),Clean) <- withClient ((cfg November2025){beforeIssue=before}) link $ \c -> do
      step <- prepareStep c 3000 spec pln basket
      done <- newEmptyMVar
      _ <- forkFinally (perform step) (putMVar done)
      result <- takeMVar done
      Just h <- stepObserver step >>= callHistory
      Done h2 d <- start c 3000 "north"
      k <- readIORef hits
      unless (tag d=="accepted 250" && k==(if cancel then 1 else 2)) (fail "cancelled handshake")
      print ("before first post",cancel,either (\e->fromException e==Just ThreadKilled) (const False) result,summary h,summary h2,tag d,k)
    pure ()

  putStrLn "PASS November setup resumes only before first issue"
  -- A legitimate display-only tool has no output schema. Keep the rendered result out of the journal.
  forM_ ["accepted","refusal","peer"] $ \mode -> forM_ [False,True] $ \interrupt -> do
    entered <- newEmptyMVar
    paused <- newEmptyMVar
    hits <- newIORef (0::Int)
    let bridge rid f = do
          let business = method f==Just (String "tools/call")
              cache = ["ttlMs".=(0::Int),"cacheScope".=String "private"]
              fields | business && mode=="refusal" = ["isError".=True,"content".= ([]::[Value])]
                     | business = ["content".=[object ["type".=String "text","text".=String "reference: R-143"]]]
                     | method f==Just (String "tools/list") = ["tools".=[object ["name".=String "shop.display","inputSchema".=schema (input spec)]]]++cache
                     | otherwise = ["supportedVersions".=[String "2026-07-28"],"capabilities".=object ["tools".=object []]]++cache
              payload | business && mode=="peer" = "error".=object ["code".=(-32602::Int),"message".=String "bad order"]
                      | otherwise = "result".=object fields
              body=L.toStrict (encode (object ["jsonrpc".=String "2.0","id".=rid,payload]))
              release=when business (putMVar entered () >> takeMVar paused)
          when business (modifyIORef' hits (+1))
          pure (Incoming 200 [] (pure (Right body)) release)
    link <- httpConnection July2026 bridge (pure ()) (pure ())
    ((),closed) <- withClient ((cfg July2026){releaseGraceUs=2000000}) link $ \c -> do
      step <- prepareContent c 3000 "shop.display" (input spec) basket
      view <- stepObserver step
      done <- newEmptyMVar
      worker <- forkFinally (perform step) (putMVar done)
      takeMVar entered
      Just (Finished _ before) <- pollResult view
      if interrupt then killThread worker else putMVar paused ()
      outcome <- takeMVar done
      Just (Finished h after) <- pollResult view
      count <- readIORef hits
      let valid=case before of
            Accepted [TextBlock "reference: R-143"] _ -> mode=="accepted"
            Refused _ -> mode=="refusal"
            Failed (PeerError (-32602) _) _ -> mode=="peer"
            _ -> False
      unless (valid && before==after && count==1 && effectEvidence h==Correlated &&
        either (\e->interrupt && fromException e==Just ThreadKilled) (const (not interrupt)) outcome)
        (fail "display result lost")
      print ("display",interrupt,tag after,summary h,effectEvidence h,count)
    case closed of
      Clean | not interrupt -> pure ()
      Quarantined ReleaseInterrupted Clean | interrupt -> pure ()
      _ -> fail "display retirement"
  putStrLn "PASS installed display outcome survives worker interruption"
  -- A context gate occupied by an issue-time clock and an independent preparer.
  do
    ctx <- newContext
    gate <- newEmptyMVar
    pause <- newEmptyMVar
    armed <- newIORef False
    let before _ = writeIORef armed True
        clock = do
          pending <- atomicModifyIORef' armed (\x -> (False,x))
          when pending (putMVar gate () >> takeMVar pause)
          pure 0
    link <- fixture (\_ -> fail "no peer")
    ((),Clean) <- withClient ((cfg July2026){beforeIssue=before,context=ctx,now=clock}) link $ \c -> do
      done <- newEmptyMVar
      _ <- forkFinally (start c 3000 "north") (putMVar done)
      takeMVar gate
      plain <- timeout 150000 (prepareStep c 10 spec pln basket)
      Right privateKey <- pure (vendorKey "org.example/quote")
      checked <- timeout 150000 (prepareChecked (Requirement privateKey declaration declaration) c 10 spec pln basket)
      rotating <- timeout 150000 (rotate ctx)
      unless (maybe False (const True) plain && maybe False (const True) checked && rotating==Just ()) (fail "context gate blocked by clock")
      putStrLn "PASS context capture and rotation independent of clock callbacks"
      putMVar pause ()
      void (takeMVar done)
    pure ()
