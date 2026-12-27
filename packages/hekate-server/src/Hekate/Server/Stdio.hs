{-# LANGUAGE OverloadedStrings #-}
module Hekate.Server.Stdio (serveProfile, serve) where

import Control.Applicative ((<|>))
import Control.Concurrent
import Control.Exception (AsyncException(ThreadKilled), fromException, SomeException, try,
                          mask, mask_, onException, throwIO, uninterruptibleMask_)
import Control.Monad (unless, when, void, forM_)
import Data.Aeson (Value(..), decodeStrict', object, (.=))
import qualified Data.ByteString as B
import Data.Text (Text)
import System.IO (Handle)
import qualified Hekate.Server.Engine as S
import qualified Hekate.Server.Runtime as R
import Hekate.Shared
import Hekate.Shared.Protocol (bytes, cancellation, cleanRequest, date, field, get, maxFrame,
                              meta, readFrame, serialized, validClientFields, validId,
                              validRequestMeta, writeFrame)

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
