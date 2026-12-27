{-# LANGUAGE OverloadedStrings #-}
{-# OPTIONS_GHC -Wno-deprecations #-}
-- Run the July WAI application with a controlled stream writer.
module StreamScope where

import Control.Concurrent
import Control.Exception
import Control.Monad (forM_,replicateM_,unless)
import Data.IORef
import qualified Main as Peer
import Hekate.Client.Engine (Binding(Http))
import Hekate.Contract (Revision(July2026), noArguments)
import qualified Hekate.Server.Engine as S
import qualified Network.HTTP.Types as H
import qualified Network.Wai as W
import System.IO.Error (ioeGetErrorString)
import System.Timeout (timeout)

run :: Bool -> Int -> IO ()
run writerFault extra = do
  entered <- newEmptyMVar
  retiring <- newEmptyMVar
  released <- newEmptyMVar
  permit <- newEmptyMVar
  waiting <- newEmptyMVar
  done <- newEmptyMVar
  never <- newEmptyMVar
  let handler _ () = (putMVar entered () >> takeMVar never) `finally`
                     (putMVar retiring () >> takeMVar permit >> putMVar released ())
  Right svc <- S.buildDisplay Nothing July2026 Http 0 "shop.hours" "Open" noArguments Nothing handler
  body <- newIORef "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"shop.hours\",\"arguments\":{},\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}"
  block <- newEmptyMVar
  let req = W.defaultRequest
        { W.requestMethod="POST", W.rawPathInfo="/mcp"
        , W.requestHeaders=[("Mcp-Method","tools/call"),("Mcp-Name","shop.hours"),
                            ("MCP-Protocol-Version","2026-07-28"),("Content-Type","application/json"),
                            ("Accept","application/json, text/event-stream")]
        , W.requestBody=atomicModifyIORef' body (\b -> ("",b)) }
      send r = do
        unless (W.responseStatus r == H.status200) (fail "unexpected response")
        takeMVar entered
        putMVar waiting ()
        if writerFault then do
          let (_,_,stream) = W.responseToStream r
          stream (\write -> write (\_ -> ioError (userError "closed writer")) (pure ()))
          fail "stream did not write"
        else takeMVar block
      owner = Peer.app July2026 True svc req send
      completed outcome = do
        stillOpen <- isEmptyMVar released
        putMVar done (stillOpen,outcome)
  tid <- forkFinally owner completed
  takeMVar waiting
  unless writerFault (throwTo tid UserInterrupt)
  takeMVar retiring
  replicateM_ extra (throwTo tid ThreadKilled)
  early <- timeout 100000 (readMVar done)
  putMVar permit ()
  readMVar released
  (stillOpen, result) <- readMVar done
  case (early, stillOpen, result) of
    (Nothing,False,Left err)
      | writerFault && fmap ioeGetErrorString (fromException err) == Just "closed writer" -> pure ()
      | not writerFault && fromException err == Just UserInterrupt -> pure ()
    _ -> fail "stream owner escaped cleanup or lost the original failure"
  print (writerFault,extra,"released before exit" :: String)

main :: IO ()
main = forM_ [False,True] $ \writerFault -> forM_ [0,1,2] (run writerFault)
