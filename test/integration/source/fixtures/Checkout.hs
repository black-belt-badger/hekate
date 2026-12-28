{-# LANGUAGE OverloadedStrings #-}
-- A single executable with two independent stdio roles. Diagnostics stay on stderr.
module Main where
import Data.IORef
import System.Environment (getArgs)
import System.IO
import Hekate.Client.Engine
import Hekate.Contract
import qualified Hekate.Client.Stdio as D
import qualified Hekate.Server.Stdio as D
import qualified Consumer as C
import qualified QuoteTerms as Q

main :: IO ()
main = do
  [mode] <- getArgs
  hSetBuffering stdout NoBuffering
  Right amount <- pure (portable 250)
  Right units <- pure (portable 3)
  let terms = Q.Terms "v1" "item" amount "PLN"
  if mode=="client" then do
    link <- D.stdio July2026 stdin stdout
    ((),Clean) <- withClient (standardSettings July2026 Stdio) link $ \client -> do
      end <- deadlineAfter 5000
      Right purchase <- Q.propose client end terms (C.Basket "north" units)
      let confirm p = do
            let review=Q.review p
                details=Q.details review
            hPutStrLn stderr ("review "++show (Q.generation details)++" "++show (integer (Q.total details)))
            -- This example's policy is exact equality with a local order.
            if Q.terms details==terms && Q.quantity details==units && Q.area details=="north" &&
                 integer (Q.total details)==750 then Q.submit p (Q.consent review) else Q.refuse p
          finishOrder p = do
            decision <- confirm p
            case decision of
              Q.ReviewReady -> do
                Just () <- Q.withReview p finishOrder
                pure ()
              Q.Settled _ (Accepted value _) -> hPutStrLn stderr ("accepted "++show value)
              Q.Reconcile _ _ -> hPutStrLn stderr "reconcile"
              _ -> fail "unexpected settlement"
      finishOrder purchase
    pure ()
  else do
    let variant=case mode of
          "initial" -> Q.Immediate
          "extra" -> Q.Adjust 1
          "short" -> Q.Adjust (-1)
          "currency" -> Q.ChangeCurrency
          _ -> Q.Ask
    effects <- newIORef 0
    service <- Q.publishWith Stdio variant terms effects
    D.serveProfile July2026 stdin stdout service
    count <- readIORef effects
    hPutStrLn stderr ("effects "++show count)
