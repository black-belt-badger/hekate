{-# LANGUAGE OverloadedStrings #-}
module Main where
import Control.Monad (forM,unless,forM_)
import Control.Exception (evaluate)
import qualified QuoteTerms as Q
import qualified Data.ByteString as B
import Data.IORef
import qualified Data.Text as T
import qualified Author
import Consumer
import Hekate.Client.Engine
import Hekate.Contract
import qualified Hekate.Server.Engine as S
import System.Mem (performMajorGC)
import GHC.Stats
import System.Environment (getArgs)
import Data.Word (Word64)


live :: IO Word64
live = performMajorGC >> (gcdetails_live_bytes . gc <$> getRTSStats)
main :: IO ()
main = do
  [kind] <- getArgs
  Right spec <- pure quote
  Right n <- pure (portable 3)
  Right price <- pure (portable 250)
  let original=Q.Terms "v1" "item" price "PLN"
  count <- newIORef 0
  service <- Author.service July2026 Http 0 "Region" count
  seller <- Q.publishWith Http Q.Immediate original count
  startBytes <- live
  observers <- forM [1..48::Int] $ \i -> do
    buf <- newIORef $! B.replicate (1000000+i) (fromIntegral i)
    let send _ frame = do
          b <- readIORef buf
          unless (B.last b==fromIntegral i) (fail "buffer")
          S.exchange (if take 5 kind=="quote" then seller else service) frame
    link <- connection July2026 Http send (pure ()) (pure ())
    let basket=Basket (T.pack "north") n
    (view,Clean) <- withClient (defaults July2026 Http (pure 0)) link $ \c -> do
      if take 5 kind=="quote" then do
        Right p <- Q.propose c 3000 original basket
        view <- Q.watch p
        Q.Settled _ (Accepted 750 _) <- Q.submit p (Q.consent (Q.review p))
        if kind=="quote-force" then evaluate view else pure view
      else if take 4 kind=="next" then do
        Waiting _ k <- start c 3000 "wait"
        view <- nextObserver k
        Done _ (Accepted 750 _) <- continueStep k
        if kind=="next-force" then evaluate view else pure view
      else do
        step <- prepareStep c 3000 spec pln basket
        view <- stepObserver step
        Finished _ (Accepted 750 _) <- perform step
        if kind=="step-force" then evaluate view else pure view
    pure view
  observed <- live
  unless (observed<startBytes+5000000) (fail "unread observer retains action")
  let inspect view = do
        Just (Finished _ (Accepted 750 _)) <- pollResult view
        pure ()
  forM_ observers inspect
  after <- live
  forM_ observers inspect
  print (kind,startBytes,observed,after)
