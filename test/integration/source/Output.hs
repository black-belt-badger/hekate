{-# LANGUAGE OverloadedStrings #-}
-- A white-box check of the actual gate used by every stdio producer.
module Main where

import Control.Concurrent
import Control.Exception (try)
import Control.Monad (unless,forM)
import qualified Data.ByteString as B
import System.IO (hClose,hFlush)
import System.Posix.IO (createPipe,fdToHandle)
import Hekate.Output (serialized)

main :: IO ()
main = do
  writer <- newMVar True
  (r,w) <- createPipe
  input <- fdToHandle r
  output <- fdToHandle w
  failed <- newEmptyMVar
  continue <- newEmptyMVar
  done <- newEmptyMVar
  let send action = try (serialized writer action) :: IO (Either IOError ())
  _ <- forkIO $ do
    result <- send $ do
      B.hPut output "prefix"
      hFlush output
      putMVar failed ()
      takeMVar continue
      fail "write failed"
    putMVar done result
  takeMVar failed
  waiters <- forM ["request","notification","ping","cancel"] $ \msg -> do
    answer <- newEmptyMVar
    _ <- forkIO (send (B.hPut output msg) >>= putMVar answer)
    pure answer
  putMVar continue ()
  Left _ <- takeMVar done
  writes <- mapM takeMVar waiters
  hClose output
  raw <- B.hGetContents input
  unless (all (either (const True) (const False)) writes && raw=="prefix")
    (fail "poison blocks every queued producer")
  putStrLn "PASS poison blocks every queued producer"
