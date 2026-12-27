{-# LANGUAGE OverloadedStrings #-}
-- A measurement, not a platform-independent limit. Both a run and its
-- forced outcome remain reachable across the second major collection.
module Main where

import qualified Author
import Consumer
import Control.Monad (forM,unless)
import Data.IORef
import qualified Data.Text as T
import GHC.Stats (getRTSStats,gc,gcdetails_live_bytes,max_live_bytes)
import System.Mem (performMajorGC)
import Hekate.Client.Engine
import Scope (cleanScope)
import Hekate.Contract
import qualified Hekate.Server.Engine as Server

main :: IO ()
main = do
  Right spec <- pure quote
  Right n <- pure (portable 3)
  count <- newIORef 0
  svc <- Author.service July2026 Http 0 "Region" count
  peer <- fixture (Server.exchange svc)
  let live = performMajorGC >> (gcdetails_live_bytes . gc <$> getRTSStats)
  cleanScope (defaults July2026 Http (pure 0)) peer $ \c -> do
    baseline <- live
    held <- forM [1..256::Int] $ \i -> do
      run <- newRun c
      let reject _ = Left (T.replicate (500000+i) "x") :: Either T.Text Integer
      result <- finish <$> invoke run 5000 spec reject (Basket "north" n)
      case result of
        Finished _ (Failed (Domain msg) _) | T.length msg==160 -> pure (run,result)
        _ -> fail "unbounded diagnostic"
    retained <- live
    peak <- max_live_bytes <$> getRTSStats
    checks <- forM held $ \(run,result) -> do
      h <- history run
      pure (case result of Finished before (Failed (Domain msg) (Just _)) -> h==before && T.length msg==160; _ -> False)
    unless (and checks && length checks==256) (fail "measurement lost evidence")
    putStrLn ("PASS 256 referenced runs and outcomes, baseline/held/peak live bytes " ++ show (baseline,retained,peak))
  performMajorGC
  released <- gcdetails_live_bytes . gc <$> getRTSStats
  putStrLn ("live bytes after scope " ++ show released)
