{-# LANGUAGE OverloadedStrings #-}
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

data Kept = Report !Review | Token !Choice | Evidence !(Watch Integer)
live :: IO Word64
live = performMajorGC >> (gcdetails_live_bytes . gc <$> getRTSStats)
main :: IO ()
main = do
  [kind] <- getArgs
  count <- newIORef 0
  service <- seller Http "single" count
  let basket=Basket "north" 3 250
  Right req <- pure (orderRequest basket)
  startBytes <- live
  kept <- forM [1..48::Int] $ \i -> do
    buf <- newIORef $! B.replicate (1000000+i) (fromIntegral i)
    let send _ frame = do
          b <- readIORef buf
          unless (B.last b==fromIntegral i) (fail "buffer")
          Server.exchange service frame
    link <- connection July2026 Http send (pure ()) (pure ())
    (item,Clean) <- withClient (defaults July2026 Http (pure 0)) link $ \c ->
      if kind `elem` ["choice","watch"] then do
        Right saved <- withInteraction c 3000 req $ \o -> do
          let issue t = do
                Just w <- authorize o t
                Updated <- execute w
                pure ()
          Snapshot _ (Offered t) <- snapshot o
          issue t
          Snapshot _ (Offered u) <- snapshot o
          v <- watch o
          issue u
          evaluate (if kind=="choice" then Token u else Evidence v)
        pure saved
      else do
        reviews <- newIORef []
        Confirmed 750 _ <- checkout c 3000 basket (\r -> modifyIORef' reviews (r:) >> pure Approve)
        [follow,initial] <- readIORef reviews
        let r=if kind=="review" then initial else follow
        if kind=="epoch" then evaluate (contextVersion r==Just 0) >> pure () else pure ()
        evaluate (Report r)
    pure item
  observed <- live
  let inspect (Evidence v) = do
        Observation _ _ (Settled (Accepted 750 _)) <- observe v
        pure ()
      inspect (Token t) = unless (generation t==1 && choiceEpoch t==Just 0 && proposal t/=Nothing) (fail "choice")
      inspect (Report r) = unless (contextVersion r==Just 0 && total r==750 &&
                                roundNumber r==(if kind=="review" then 0 else 1)) (fail "review")
  forM_ kept inspect
  after <- live
  forM_ kept inspect
  48 <- readIORef count
  print (kind,startBytes,observed,after)
  unless (observed<startBytes+5000000) (fail "retained executable capture")


checkout :: Client s -> Integer -> Basket -> (Review -> IO Approval) -> IO Resolution
checkout c end b decide = do
  (purchase,_) <- preparePurchase c end b
  Just answer <- runPurchase purchase decide
  pure answer
