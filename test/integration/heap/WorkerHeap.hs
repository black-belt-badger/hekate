{-# LANGUAGE OverloadedStrings, GADTs #-}
module Main where
import Control.Monad (forM,unless,forM_)
import Control.Exception (evaluate)
import qualified Data.ByteString as B
import Data.IORef
import Checkout
import SellerPolicy
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import qualified Hekate.Server as Server
import System.Mem (performMajorGC)
import GHC.Stats
import System.Environment (getArgs)
import Data.Word (Word64)

data Kept where
  Result :: Execution -> Kept
  View :: Snapshot Integer -> Kept
  Token :: Choice -> Kept
  HistoryOnly :: History -> Kept
  Owned :: Watch Integer -> Kept
  Used :: Work s -> Kept
live :: IO Word64
live = performMajorGC >> (gcdetails_live_bytes . gc <$> getRTSStats)
main :: IO ()
main = do
  [kind] <- getArgs
  count <- newIORef 0
  let basket=Basket "north" 3 250
  Right req <- pure (orderRequest basket)
  startBytes <- live
  kept <- forM [1..48::Int] $ \i -> do
    service <- seller Http (if kind=="terminal" then "initial" else "single") count
    buf <- newIORef $! B.replicate (1000000+i) (fromIntegral i)
    let send _ frame = do
          b <- readIORef buf
          unless (B.last b==fromIntegral i) (fail "buffer")
          Server.exchange service frame
    link <- connection July2026 Http send (pure ()) (pure ())
    (item,Clean) <- withClient (defaults July2026 Http (pure 0)) link $ \c ->
      do
        Right saved <- withInteraction c 3000 req $ \o -> do
          Snapshot _ (Offered t) <- snapshot o
          Just job <- authorize o t
          result <- execute job
          snap@(Snapshot h state) <- snapshot o
          v <- watch o
          case kind of
            "used" -> pure (Used job)
            "strict" -> evaluate result >> pure (Result result)
            "snapshot" -> pure (View snap)
            "watch" -> pure (Owned v)
            "history" -> pure (HistoryOnly h)
            "choice" -> case state of Offered u -> pure (Token u); _ -> fail "no choice"
            _ -> pure (Result result)
        pure saved
    pure item
  observed <- live
  let inspect (Result r) = unless (r==Updated) (fail "execution")
      inspect (View (Snapshot _ (Offered u))) = inspect (Token u)
      inspect (View _) = fail "snapshot"
      inspect (Owned v) = observe v >> pure ()
      inspect (Token t) = unless (generation t==1 && choiceEpoch t==Just 0) (fail "choice")
      inspect (Used job) = execute job >>= \answer -> unless (answer==Superseded) (fail "used Work")
      inspect (HistoryOnly (History _ _ rows)) = unless (length rows==3) (fail "history")
  forM_ kept inspect
  after <- live
  forM_ kept inspect
  n <- readIORef count
  unless (n==if kind=="terminal" then 48 else 0) (fail "effect count")
  print (kind,startBytes,observed,after)
  unless (observed<startBytes+5000000) (fail ("retained worker "++kind))
