{-# LANGUAGE OverloadedStrings #-}
module Main where

import qualified Author
import Consumer
import Control.Concurrent
import Control.Exception (SomeException,bracket,catch,mask,onException,throwIO,try)
import Control.Monad (forever)
import qualified Stream
import System.Timeout (timeout)
import qualified Data.ByteString as B
import qualified Data.ByteString.Base64 as Base64
import qualified Data.ByteString.Char8 as C
import Data.ByteString.Builder (byteString)
import qualified Hekate.Client.Stdio as D
import qualified Hekate.Server.Stdio as D
import qualified Hekate.Framing as D
import qualified Data.CaseInsensitive as CI
import Data.IORef
import Data.Aeson (object,(.=),decodeStrict')
import qualified Data.Text as T
import Data.Text.Encoding (decodeLatin1,decodeUtf8,encodeUtf8)
import GHC.Clock (getMonotonicTimeNSec)
import qualified Network.HTTP.Types as H
import qualified Network.Wai as W
import qualified Network.Wai.Handler.Warp as Warp
import System.Environment (getArgs)
import System.IO
import System.Posix.IO (setFdOption, stdOutput, FdOption(NonBlockingRead))
import Hekate.Client.Engine
import qualified Hekate.Client as Public
import Hekate.Contract
import qualified Hekate.Server.Engine as S
import Hekate.Wire (maxFrame,get,bytes)

clock :: IO Integer
clock = fmap ((`div` 1000000) . toInteger) getMonotonicTimeNSec

app :: Revision -> Bool -> S.Service -> W.Application
app rev sse svc req respond
  | W.rawPathInfo req /= "/mcp" = empty H.status404
  | W.requestMethod req /= "POST" = respond (W.responseBuilder H.status405 [("Allow","POST")] mempty)
  | lookup "Origin" (W.requestHeaders req) /= Nothing = empty H.status403
  | otherwise = readBody 0 []
  where
    empty code = respond (W.responseBuilder code [] mempty)
    readBody n chunks = do
      chunk <- W.getRequestBodyChunk req
      let size = n + B.length chunk
      if size > maxFrame then empty H.status413
      else if not (B.null chunk) then readBody size (chunk:chunks)
      else do
        -- Strip HTTP field-line padding once, before sentinel decoding.
        -- Retain every occurrence and all whitespace inside the value.
        -- Preserve each field octet one-to-one. The service validates
        -- recognized literals as ASCII and decodes UTF-8 only inside Base64.
        let ows c = c == 32 || c == 9
            value = decodeLatin1 . B.dropWhileEnd ows . B.dropWhile ows
            hs = [(decodeLatin1 (CI.original k),value v) | (k,v) <- W.requestHeaders req]
        let frame = Frame hs (B.concat (reverse chunks))
        if sse && rev == July2026 then live frame else S.exchange svc frame >>= normal
    -- Start a stream only after method, headers and arguments have passed.
    -- Each heartbeat makes a closed peer observable while the handler runs.
    live frame = mask $ \restore -> do
      first <- newEmptyMVar
      finished <- newEmptyMVar
      let run = S.onValidated svc (putMVar first Nothing) frame
          publish result = do
            let reply = either (const (Response 500 [] B.empty)) id result
            -- A refusal precedes validation. After validation the first cell
            -- stays full, even if the writer exits before reading it.
            _ <- tryPutMVar first (Just reply)
            putMVar finished reply
      tid <- forkFinally (restore run) publish
      outcome <- try @SomeException $ restore $ do
        initial <- readMVar first
        case initial of
          Just r -> normal r
          Nothing -> respond (W.responseStream H.status200 [("Content-Type","text/event-stream")] $ \push flush -> do
            let wait = do
                  event <- timeout 25000 (readMVar finished)
                  case event of
                    Just (Response _ _ body) -> push (byteString ("data: " <> body <> "\n\n")) >> flush
                    Nothing -> push (byteString ": pending\n\n") >> flush >> wait
            push (byteString ": open\n\n")
            flush
            wait)
      settled <- tryReadMVar finished
      case settled of
        Just _ -> either throwIO pure outcome
        Nothing -> do
          -- Either sending the stop or waiting for the handler can block.
          -- One helper owns both. Retain the first writer or caller failure
          -- through any further interruptions of the owner's wait.
          retired <- newEmptyMVar
          _ <- forkFinally (killThread tid >> readMVar finished) (putMVar retired)
          let await original = do
                joined <- try @SomeException (readMVar retired)
                case joined of
                  Left later -> await $! original >> Left later
                  Right stop -> either throwIO pure (original <* stop)
          await outcome
    normal (Response code extra raw) = do
        let stream = sse && code == 200
            typ = if stream then "text/event-stream" else "application/json"
            out = if stream then "data: " <> raw <> "\n\n" else raw
            headers = [(CI.mk (encodeUtf8 k),encodeUtf8 v) | (k,v) <- extra]
        let statusCode = H.mkStatus code ""
            responseHeaders = ("Content-Type",typ):headers
        if stream then respond (W.responseStream statusCode responseHeaders $ \push flush -> do
          push (byteString ": open\n\n")
          flush
          push (byteString out)
          flush)
        else respond (W.responseBuilder statusCode responseHeaders (byteString out))

-- A body deadline may interrupt the consumer halfway through a relay frame.
-- Keep the bounded stdin decoder alive so retirement can read the next frame.
withPeerInput :: Binding -> (IO (Maybe B.ByteString) -> IO a) -> IO a
withPeerInput binding use = do
  readOne <- D.readFrameUpTo (6 * maxFrame + 4096) stdin
  case binding of
    Stdio -> use readOne
    Http -> do
      frames <- newEmptyMVar
      let pump = do
            result <- try @IOError readOne
            case result of
              Right (Just _) -> putMVar frames result >> pump
              _ -> forever (putMVar frames result)
      bracket (forkIOWithUnmask (\unmask -> unmask pump)) killThread $ \_ ->
        use (takeMVar frames >>= either throwIO pure)

main :: IO ()
main = do
  hSetBuffering stdout NoBuffering
  setFdOption stdOutput NonBlockingRead True
  args <- getArgs
  case args of
    [mode,version] | elem version ["nov","jul"] -> do
      let rev = if version == "nov" then November2025 else July2026
      effects <- newIORef 0
      case mode of
        clientMode | elem clientMode ["client","http-client","http-text","http-reuse","http-ping-reuse","http-expire","http-cancel","silent","blocked"] || "display=" `T.isPrefixOf` T.pack clientMode -> withPeerInput binding $ \readOne -> do
          exchanges <- newIORef (0::Int)
          let packet = ((>>= decodeStrict') <$> readOne) `catch` \(_::IOError) -> Stream.problem "bridge frame error"
              bridge rid (Frame hs raw) = do
                ident <- atomicModifyIORef' exchanges (\i -> (i+1,i+1))
                let sendControl k = C.putStrLn (bytes (object [k .= ident]))
                    receive = do
                      envelope <- packet
                      case envelope of
                        Just v | get "exchange" v == Just ident -> pure v
                               | Just previous <- get "exchange" v, previous < ident -> receive
                        _ -> Stream.problem "bridge exchange error"
                    pull = sendControl "pull" >> Just <$> receive
                    close = sendControl "closed"
                    retired child = do
                      packetValue <- receive
                      if get "retired" packetValue==Just True && get "control" packetValue==Just child
                        then pure () else retired child
                    retire v = close >> if get "managed" v==Just True then retired False else pure ()
                    respond value = do
                      C.putStrLn (bytes (object ["respond" .= ident,"response" .= value]))
                      let end = sendControl "controlClosed" >> retired True
                      (do
                        headPacket <- receive
                        case (get "status" headPacket,get "headers" headPacket) of
                          (Just code,Just extra) -> pure (ControlPost code extra
                            (sendControl "controlPull" >> receive >>= decodeEntity) end)
                          _ -> Stream.problem "ping response head missing") `onException` end
                    entity v reply
                      | get "stream" v == Just True = Right <$> Stream.eventsWithPing rev rid pull reply
                      | get "entity" v == Just True = sendControl "pull" >> receive >>= decodeEntity
                      | otherwise = decodeEntity v
                    decodeEntity v
                      | get "short" v == Just True = pure (Left ShortBody)
                      | get "unsupported" v == Just True = pure (Left WrongMedia)
                      | Just encoded <- get "body64" v, Right payload <- Base64.decode (encodeUtf8 encoded) =
                          pure (Right payload)
                      | Just payload <- get "body" v = pure (Right (encodeUtf8 payload))
                      | otherwise = pure (Left ReadFailure)
                    exchange = do
                      C.putStrLn (bytes (object ["exchange" .= ident,"headers" .= hs,"body" .= decodeUtf8 raw]))
                      v <- receive
                      case (get "status" v,get "headers" v) of
                        (Just code,Just extra) -> pure (Interactive code extra (entity v) respond (retire v))
                        _ -> Stream.problem "bridge response error"
                exchange `onException` close
              area = if clientMode == "blocked" then T.replicate 50000 "x" else "north"
              duration = if elem clientMode ["silent","blocked","http-cancel"] then 500 else 10000
          link <- if binding == Stdio then D.stdio rev stdin stdout else httpConnection rev bridge (pure ()) (pure ())
          t <- clock
          ((),Clean) <- withClient (standardSettings rev binding) link $ \client ->
            case display of
              Nothing | clientMode=="http-text" -> do
                Right req <- pure (Public.readText "shop.hours" noArguments ())
                Right () <- Public.withInteraction client (t+duration) req $ \owner -> do
                  Public.Snapshot _ (Public.Offered choice) <- Public.snapshot owner
                  Just job <- Public.authorize owner choice
                  Public.Updated <- Public.execute job
                  Public.Snapshot _ (Public.Ended result) <- Public.snapshot owner
                  case result of
                    Accepted ["open 9–5"] _ -> hPutStrLn stderr "displayed"
                    _ -> fail (show result)
                pure ()
              Nothing | clientMode=="http-ping-reuse" -> do
                Finished (History _ _ rows) (Failed SessionExpired _) <- finish <$> start client (t+5000) area
                [parent] <- pure (filter ((==Invoke) . purpose) rows)
                [child] <- pure (controls parent)
                if status parent==Just 200 && evidence parent==PossiblyIssued &&
                   postStatus child==Just 404 && postCause child==Just SessionExpired &&
                   postRelease child==Just Released && recovery parent==Just Recovered
                  then hPutStrLn stderr "SessionExpired on control POST, parent uncertain, recovered"
                  else fail (show rows)
                Finished _ (Accepted 750 _) <- finish <$> start client (t+10000) area
                hPutStrLn stderr "fresh lookup succeeded"
              Nothing | clientMode=="http-expire" -> do
                Finished (History _ _ rs) (Failed SessionExpired _) <- finish <$> start client (t+500) area
                let original = last rs
                if status original==Just 404 && bodyIssue original==Just Deadline &&
                   recovery original==Just (RecoveryFailed Deadline)
                  then hPutStrLn stderr "SessionExpired after body deadline"
                  else fail (show rs)
                Finished (History _ _ []) (Failed ReconnectRequired _) <- finish <$> start client (t+5000) area
                hPutStrLn stderr "ReconnectRequired before next list"
              Nothing | clientMode=="http-reuse" -> do
                Finished h (Failed Deadline _) <- finish <$> start client (t+500) area
                case effectEvidence h of
                  PossiblyIssued -> hPutStrLn stderr "deadline observed"
                  _ -> fail "lost evidence"
                Finished _ (Accepted 750 _) <- finish <$> start client (t+10000) area
                hPutStrLn stderr "same client accepted"
              Nothing -> do
                answer <- finish <$> start client (t+duration) area
                case answer of
                  Finished _ (Accepted 750 _) -> hPutStrLn stderr "accepted"
                  _ -> do
                    case answer of
                      Finished (History _ (Terminated why) _) (Failed cause' _)
                        | why == cause' -> hPutStrLn stderr ("terminal " ++ show why)
                      _ -> pure ()
                    hPrint stderr answer
                    fail "consumer did not observe 750 PLN cents"
              Just key -> do
                Right toolSpec <- pure quote
                Right units' <- pure (portable 3)
                run <- newRun client
                done <- finish <$> invokeContent run (t+duration) key (input toolSpec) (Basket area units')
                case done of
                  Finished _ (Accepted [TextBlock "displayed"] _) -> hPutStrLn stderr "displayed"
                  _ -> fail (show done)
          pure ()
          where
            display = T.stripPrefix "display=" (T.pack clientMode)
            binding = if clientMode `elem` ["http-client","http-text","http-reuse","http-ping-reuse","http-expire","http-cancel"] || display /= Nothing then Http else Stdio
        "server" -> do
          svc <- Author.service rev Stdio 10000 "Region" effects
          D.serveProfile rev stdin stdout svc
        _ | elem mode ["http","sse","disconnect"] -> do
              svc <- Author.service rev Http 10000 "Region" effects
              Warp.testWithApplication (pure (app rev (mode /= "http") svc)) $ \port -> do
                print port
                _ <- getLine
                if mode == "disconnect" then readIORef effects >>= print else pure ()
          | otherwise -> fail "expected client, server, http or sse"
    _ -> fail "usage: peer MODE nov|jul"
