{-# LANGUAGE OverloadedStrings #-}
-- A single outbound business lane, independent reader and serialized output.
module Hekate.Client.Stdio
  (stdio, stdioObserved, Monitor, ControlFailure(..), awaitReader, controlFailure) where

import Control.Concurrent
import Control.Exception (SomeException, try, finally, mask, onException)
import Control.Monad (when, void)
import Data.Aeson (Value(..), decodeStrict', object, (.=))
import qualified Data.ByteString as B
import Data.IORef
import System.IO (Handle)
import System.Timeout (timeout)
import Hekate.Client.Attempt (Connection, Endpoint(..), buffered, deferred)
import qualified Hekate.Client.Runtime as R
import Hekate.Shared
import Hekate.Shared.Protocol (bytes, field, get, pong, readFrame, rpc, serialized, validPing, writeFrame)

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
  pure (Endpoint (\i f -> buffered (dispatch i f)) terminate (const (readMVar joined)))
