{-# LANGUAGE OverloadedStrings #-}
-- A single outbound business lane, independent reader and serialized output.
module Hekate.Stdio (serveProfile,stdio,stdioObserved,Monitor,ControlFailure(..),awaitReader,controlFailure,serve,readFrame,readFrameUpTo) where

import Control.Applicative ((<|>))
import Control.Concurrent
import Control.Exception (AsyncException(ThreadKilled),fromException,SomeException,try,finally,mask,mask_,onException,throwIO,uninterruptibleMask_)
import Control.Monad (unless,when,void,forM_)
import Data.Aeson (Value(..),decodeStrict',object,(.=))
import qualified Data.ByteString as B
import Data.IORef
import Data.Text (Text)
import System.IO (Handle,hFlush)
import System.Timeout (timeout)
import Hekate.Attempt (Connection,Endpoint(..),buffered,deferred)
import Hekate.Contract (Revision(..))
import qualified Hekate.Runtime as R
import qualified Hekate.Server as S
import Hekate.Output (serialized)
import Hekate.Wire

-- Retain at most one bounded frame and a single 4 KiB input chunk.
readFrame :: Handle -> IO (IO (Maybe B.ByteString))
readFrame = readFrameUpTo maxFrame

readFrameUpTo :: Int -> Handle -> IO (IO (Maybe B.ByteString))
readFrameUpTo limit h = do
  buffer <- newIORef B.empty
  let next n chunks chunk = do
        let (prefix,rest) = B.break (==10) chunk
            size = n + B.length prefix
        when (size > limit) (fail "frame limit")
        if B.null rest then do
          more <- B.hGetSome h 4096
          if B.null more then if size == 0 then pure Nothing else fail "partial frame"
          else next size (prefix:chunks) more
        else do
          writeIORef buffer (B.tail rest)
          pure (Just (B.concat (reverse (prefix:chunks))))
  pure (readIORef buffer >>= next 0 [])

writeFrame :: Handle -> B.ByteString -> IO ()
writeFrame h b = pump (b <> "\n")
  where
    pump rest = do
      left <- B.hPutNonBlocking h rest
      if B.null left then hFlush h else threadDelay 1000 >> pump left

data Slot = Idle | Waiting Int R.State (MVar (Maybe B.ByteString)) | Dead

stdio :: Revision -> Handle -> Handle -> IO Connection
stdio rev input output = fst <$> stdioObserved rev input output

data ControlFailure = ControlWriteFailed | ControlTimedOut deriving (Eq,Show)
data Monitor = Monitor (MVar ()) (IORef (Maybe ControlFailure))
awaitReader :: Monitor -> IO ()
awaitReader (Monitor done _) = readMVar done
controlFailure :: Monitor -> IO (Maybe ControlFailure)
controlFailure (Monitor _ err) = readIORef err

stdioObserved :: Revision -> Handle -> Handle -> IO (Connection,Monitor)
stdioObserved rev input output = do
  monitor <- Monitor <$> newEmptyMVar <*> newIORef Nothing
  link <- deferred rev Stdio (openStdio rev input output monitor)
  pure (link,monitor)

openStdio :: Revision -> Handle -> Handle -> Monitor -> IO Endpoint
openStdio rev input output (Monitor joined problem) = do
  readOne <- readFrame input
  pending <- newMVar Idle
  writer <- newMVar True
  reader <- newEmptyMVar
  let emit b = serialized writer $ do
        slot <- readMVar pending
        case slot of
          Dead -> fail "reader terminated"
          _ -> writeFrame output b
      stop = modifyMVar_ pending $ \slot -> do
        case slot of
          Waiting _ _ reply -> void (tryPutMVar reply Nothing)
          _ -> pure ()
        pure Dead
      receive raw = case decodeStrict' raw of
        Just v | field "jsonrpc" v == Just (String "2.0") -> case (field "method" v,field "id" v) of
          (Just (String _),Nothing) -> pure ()
          (Just (String "ping"),Just i) | rev == November2025 ->
            when (validPing v) (emit (bytes (pong i)))
          (Just _,_) -> fail "unsupported reverse request"
          (Nothing,_) -> modifyMVar_ pending $ \slot -> case slot of
            Waiting i state reply | get "id" v == Just i -> do
              let (_,effects) = R.step 0 1 state R.Reply
              when (elem R.Deliver effects) (putMVar reply (Just raw))
              pure Idle
            _ -> pure slot -- late or unrelated response
        _ -> fail "invalid frame"
      loop = readOne >>= maybe (pure ()) (\b -> receive b >> loop)
      terminate = stop >> (readMVar reader >>= killThread)
      dispatch Nothing (Frame _ raw) = (emit raw `onException` terminate) >> pure (Response 202 [] B.empty)
      dispatch (Just i) (Frame _ raw) = mask $ \restore -> do
        reply <- newEmptyMVar
        modifyMVar_ pending $ \slot -> case slot of
          Idle -> pure (Waiting i R.Writing reply)
          _ -> fail "connection not idle"
        -- A partial write poisons the stream. Never append a control to it.
        restore (emit raw) `onException` terminate
        modifyMVar_ pending $ \slot -> case slot of
          Waiting j state cell -> pure (Waiting j (fst (R.step 0 1 state R.Written)) cell)
          _ -> pure slot
        let cancel = do
              let initRequest = (decodeStrict' raw >>= field "method") == Just (String "initialize")
              wrote <- timeout 100000 $ serialized writer $ do
                sendControl <- modifyMVar pending $ \slot -> case slot of
                  Waiting j state _ | j == i ->
                    pure (Idle,elem R.CancelIssued (snd (R.step 0 1 state R.Cancel)))
                  _ -> pure (slot,False)
                when (sendControl && not initRequest) $
                  writeFrame output (bytes (rpc Nothing "notifications/cancelled" (object ["requestId" .= i])))
              when (wrote == Nothing) (writeIORef problem (Just ControlTimedOut) >> terminate)
            preserve = do
              outcome <- try cancel :: IO (Either SomeException ())
              case outcome of
                Right () -> pure ()
                Left _ -> do
                  writeIORef problem (Just ControlWriteFailed)
                  void (try terminate :: IO (Either SomeException ()))
        answer <- restore (takeMVar reply) `onException` preserve
        maybe (fail "peer closed") (pure . Response 200 []) answer
  tid <- forkIOWithUnmask $ \unmask -> unmask loop `finally` (stop >> putMVar joined ())
  putMVar reader tid
  pure (Endpoint (\i f -> buffered (dispatch i f)) terminate (readMVar joined))

-- Administrative requests are synchronous. A cancellable tool runs separately
-- from the reader. A committed result wins a race against cancellation.
serve :: Handle -> Handle -> Exchange -> IO ()
serve input output run = serveWith November2025 input output run (\frame -> pure (S.Pending (\_ -> run frame)))

serveProfile :: Revision -> Handle -> Handle -> S.Service -> IO ()
serveProfile rev input output svc =
  serveWith rev input output (S.exchange svc) (S.receiveCall svc)

serveWith :: Revision -> Handle -> Handle -> Exchange -> (Frame -> IO S.Intake) -> IO ()
serveWith rev input output run receive = mask $ \restoreServing -> do
  readOne <- readFrame input
  writer <- newMVar True
  result <- newEmptyMVar
  readerDone <- newEmptyMVar
  jobs <- newMVar []
  let deliver b = unless (B.null b) (serialized writer (writeFrame output b))
      respond action = do
        Response _ _ out <- action
        deliver out
      route b = respond (run (Frame [] b))
      launch ident action = mask $ \restore -> do
        start <- newEmptyMVar
        done <- newEmptyMVar
        -- The reply decision and ownership of the one stop signal move
        -- together. No handler, output or interrupt delivery runs under this lock.
        state <- newMVar (R.Running,Nothing)
        let transition event = modifyMVarMasked state $ \(old,ticket) ->
              let new = R.server old event in new `seq` pure ((new,ticket),new)
            stop tid closing = modifyMVarMasked state $ \cur@(old,ticket) ->
              case ticket of
                Just _ -> pure (cur,ticket)
                Nothing -> do
                  let new = R.server old R.Abandon
                  -- Teardown may also have to retire a blocked writer.
                  if new == R.Suppressed || (closing && old == R.Committed) then do
                    sent <- newEmptyMVar
                    -- The reader can die waiting for delivery. The sender
                    -- outlives that wait and shutdown can join the same send.
                    _ <- forkFinally (killThread tid) (putMVar sent)
                    pure ((new,Just sent),Just sent)
                  else pure (cur,Nothing)
            worker = do
              takeMVar start
              let failed = do
                    (phase,_) <- readMVar state
                    when (phase == R.Suppressed) (fail "suppressed stdio handler failed")
              Response _ _ out <- action failed
              _ <- transition R.EncodeFrame
              committed <- transition R.Commit
              when (committed == R.Committed) $ do
                deliver out `onException` void (transition R.WriteFailed)
                void (transition R.Flushed)
            cleanup outcome = uninterruptibleMask_ $ do
              (phase,_) <- readMVar state
              case outcome of
                Left err | phase /= R.Suppressed || fromException err /= Just ThreadKilled ->
                  void (tryPutMVar result (Left err))
                _ -> pure ()
              modifyMVar_ jobs (pure . filter (\(k,_,_) -> k /= ident))
              putMVar done ()
        admitted <- modifyMVar jobs $ \xs -> do
          when (any (\(k,_,_) -> k == ident) xs) (fail "duplicate active ID")
          if length xs >= 8 then pure (xs,False) else do
            tid <- forkFinally (restore worker) cleanup
            pure ((ident,stop tid,done):xs,True)
        if admitted then putMVar start () else do
          let refused = bytes (object ["jsonrpc".=String "2.0","id".=ident,
                        "error".=object ["code".=(1001::Int),"message".=String "Busy"]])
          when (B.length refused > maxFrame) (fail "unrepresentable correlation ID")
          deliver refused
      awaitSignal = mapM_ (\sent -> readMVar sent >>= either throwIO pure)
      cancel ident = do
        current <- readMVar jobs
        forM_ current $ \(k,stop,_) -> when (k == ident) (stop False >>= awaitSignal)
      -- The normal service produces dated errors. Route invalid envelopes to
      -- it before allocating a slot. No valid handler can run on the reader.
      admissible v = case field "params" v of
        Just p@(Object _) ->
          let hasText k obj = case field k obj of Just (String _) -> True; _ -> False
              infoOk = case meta "clientInfo" p of
                Nothing -> True
                Just info -> hasText "name" info && hasText "version" info
          in case rev of
            November2025 -> validRequestMeta p && field "task" p==Nothing
            July2026 -> validClientFields p && infoOk && meta "protocolVersion" p==Just (String (date July2026))
        _ -> False
      process b = case decodeStrict' b of
        Just v -> do
          -- A malformed frame can still make route emit a correlated error.
          -- Reserve the whole response ID space before choosing an error path.
          forM_ (field "id" v) $ \i -> when (validId i) $ do
            active <- readMVar jobs
            when (any (\(k,_,_) -> k == i) active) (fail "duplicate active ID")
          case (field "jsonrpc" v, get "method" v :: Maybe Text,field "id" v) of
            (Just (String "2.0"),Just "notifications/cancelled",Nothing) -> forM_ (cancellation rev v) cancel
            (Just (String "2.0"),Just "tools/call",Just i) | validId i && cleanRequest v && admissible v -> do
              intake <- receive (Frame [] b)
              case intake of
                S.Denied reply -> respond reply
                S.Pending action -> launch i action
            _ -> route b
        _ -> route b
      loop = readOne >>= maybe (pure ()) (\b -> process b >> loop)
      drain = readMVar jobs >>= mapM_ (\(_,_,done) -> readMVar done)
      report outcome = mask_ $ do
        void (tryPutMVar result outcome)
        putMVar readerDone ()
  reader <- forkFinally (restoreServing (loop >> drain)) report
  let shutdown = do
        killThread reader
        readMVar readerDone
        current <- readMVar jobs
        signals <- mapM (\(_,stop,_) -> stop True) current
        mapM_ awaitSignal signals
        forM_ current $ \(_,_,done) -> readMVar done
  -- The enclosing scope owns resources borrowed by the handlers. While a
  -- cooperative shutdown is joining them, retain the first caller exception.
  -- Never restart shutdown or mask the helper uninterruptibly.
  serving <- try (restoreServing (readMVar result))
  joined <- newEmptyMVar
  _ <- forkFinally shutdown (putMVar joined)
  let await first = do
        observed <- try (readMVar joined)
        case observed of
          Left (err :: SomeException) -> await (first <|> Just err)
          Right stopped -> case first of
            Just err -> throwIO err
            Nothing -> either throwIO pure stopped
  case serving of
    Left (err :: SomeException) -> await (Just err)
    Right outcome -> await Nothing >> either throwIO pure outcome
