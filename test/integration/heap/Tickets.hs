{-# LANGUAGE OverloadedStrings #-}
module Main where
import Control.Exception (Exception,throwIO,evaluate)
import Control.Monad (forM,unless,forM_,when)
import qualified Data.ByteString as B
import GHC.Stats
import System.Mem (performMajorGC)
import Hekate.Client.Engine
import qualified Consumer
import Hekate.Contract
import System.Environment (getArgs)
import Data.Word (Word64)

data AdapterExit = AdapterExit !B.ByteString
instance Show AdapterExit where show _ = "adapter exited"
instance Exception AdapterExit

live :: IO Word64
live = performMajorGC >> (gcdetails_live_bytes . gc <$> getRTSStats)
main :: IO ()
main = do
  [kind] <- getArgs
  base <- live
  tickets <- forM [1..48::Int] $ \i -> do
    buf <- evaluate (B.replicate (1000000+i) (fromIntegral i))
    let open _ _ = fail "no dispatch expected"
        dispose = do
          unless (B.last buf == fromIntegral i) (fail "buffer")
          when (kind `notElem` ["clean","stop"]) (throwIO (AdapterExit buf))
        stop = when (kind `elem` ["stop","both","nested"]) (throwIO (AdapterExit buf))
        broken _ _ = pure (Incoming 200 [] (pure (Right "{}")) (fail "failed release"))
    link <- if kind=="nested" then httpConnection July2026 broken stop dispose
            else connection July2026 Http open stop dispose
    ((),closed) <- withClient (defaults July2026 Http (pure 0)) link $ \client ->
      when (kind=="nested") (Consumer.start client 1000 "north" >> pure ())
    when (kind=="forced") $ case closed of
      DisposalFailed -> pure ()
      _ -> fail "expected failure"
    pure $! completion link
  held <- live
  unless (held<base+5000000) (fail "completed tickets retain adapter buffers")
  let inspect ticket = do
        result <- awaitCompletion ticket
        case result of
          Clean | kind=="clean" -> pure ()
          StopFailed | kind=="stop" -> pure ()
          Quarantined ReleaseFailed BothFailed | kind=="nested" -> pure ()
          BothFailed | kind=="both" -> pure ()
          DisposalFailed | kind `elem` ["forced","lazy"] -> pure ()
          _ -> fail "ticket outcome"
  forM_ tickets inspect
  reread <- live
  forM_ tickets inspect
  after <- live
  print (kind,base,held,reread,after)
