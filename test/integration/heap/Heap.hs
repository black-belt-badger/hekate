{-# LANGUAGE OverloadedStrings #-}
module Main where
import Control.Exception (evaluate)
import Control.Monad (forM,unless)
import qualified Data.Text as T
import Data.IORef
import qualified Data.Aeson.KeyMap as K
import Data.Aeson (Value(..),decodeStrict',encode)
import qualified Data.ByteString.Lazy as L
import qualified Author
import Consumer
import Hekate.Client.Engine
import Scope (cleanScope)
import Data.Word (Word64)
import Hekate.Contract
import qualified Hekate.Server.Engine as S
import System.Mem (performMajorGC)
import GHC.Stats
import System.Environment (getArgs)
import Control.DeepSeq (force)

live :: IO Word64
live = performMajorGC >> (gcdetails_live_bytes . gc <$> getRTSStats)
main :: IO ()
main = do
  [kind] <- getArgs
  Right spec <- pure quote
  Right n <- pure (portable 3)
  count <- newIORef 0
  service <- Author.service July2026 Http 0 "Region" count
  let exchange frame = do
        original@(Response code hs b) <- S.exchange service frame
        let decorate o = K.insert "extra" (String (T.replicate 60000 "y")) o
            waiting = K.fromList [("resultType",String "input_required"),("requestState",String (T.replicate 60000 "z"))]
        case decodeStrict' b of
          Just (Object v) | Just (Object o) <- K.lookup "result" v,
                            K.member "structuredContent" o && elem kind ["raw","waiting"] -> do
            let obj = if kind=="raw" then decorate o else waiting
            pure (Response code hs (L.toStrict (encode (Object (K.insert "result" (Object obj) v)))))
          _ -> pure original
  conn <- fixture exchange
  cleanScope (defaults July2026 Http (pure 0)) conn $ \client -> do
    baseline <- live
    refs <- forM [1..96::Int] $ \i -> do
      run <- newRun client
      let size = if kind=="small" then i else 300000+i
          refine _ = Right (T.replicate size "x")
      roundValue <- invoke run 5000 spec refine (Basket "north" n)
      h <- case roundValue of
        Done snapshot (Accepted price _) | T.length price==size && kind/="waiting" -> pure snapshot
        Waiting snapshot _ | kind=="waiting" -> pure snapshot
        _ -> fail "unexpected round"
      -- Keep the run OR its snapshot. Retain neither the round nor the price.
      whenStrict kind h
      pure $! if kind=="runs" then Left run else Right h
    retained <- live
    held <- mapM (either history pure) refs
    unless (retained < baseline + 5000000) (fail ("retained application results "++show (baseline,retained)))
    _ <- evaluate (force (show held))
    forced <- live
    unless (all ((==Correlated) . effectEvidence) held && length held==96) (fail "bad history")
    print (kind,baseline,retained,forced)
  live >>= print
  where
    whenStrict "forced" h = evaluate (force (show h)) >> pure ()
    whenStrict _ _ = pure ()
