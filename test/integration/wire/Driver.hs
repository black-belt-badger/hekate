{-# LANGUAGE OverloadedStrings #-}
-- Long-lived November 2025 stdio test fixture. The process stays alive after timeout.
module Main where

import Control.Concurrent (threadDelay)
import Control.Exception (try)
import Consumer
import qualified Data.Text as T
import GHC.Clock (getMonotonicTimeNSec)
import System.Environment (getArgs)
import System.IO
import System.Posix.IO (setFdOption,stdOutput,FdOption(NonBlockingRead))
import Hekate.Client.Engine
import Hekate.Contract (Revision(..))
import qualified Hekate.Client.Stdio as D

main :: IO ()
main = do
  hSetBuffering stdout NoBuffering
  setFdOption stdOutput NonBlockingRead True
  [mode] <- getArgs
  let clock = fmap ((`div` 1000000) . toInteger) getMonotonicTimeNSec
      cfg = defaults November2025 Stdio clock
  conn <- D.stdio November2025 stdin stdout
  case mode of
    "invalid" -> do
      err <- try (withClient (cfg {maxPages=0}) conn (\_ -> pure ())) :: IO (Either IOError ((),Cleanup))
      hPrint stderr err
      threadDelay 800000
    "mismatch" -> do
      err <- try (withClient (defaults July2026 Stdio clock) conn (\_ -> pure ())) :: IO (Either IOError ((),Cleanup))
      hPrint stderr err
      threadDelay 400000
    "abandoned" -> hPutStrLn stderr "constructed" >> threadDelay 400000
    "ordinary" -> fmap fst $ withClient cfg conn $ \client -> do
      t <- clock
      result <- finish <$> start client (t+2000) "north"
      hPrint stderr result
    "partial" -> fmap fst $ withClient cfg conn $ \client -> do
      t <- clock
      result <- finish <$> start client (t+600) (T.replicate 50000 "x")
      hPrint stderr result
      threadDelay 1000000
    _ -> fail "unknown mode"
