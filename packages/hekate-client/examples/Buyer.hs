{-# LANGUAGE OverloadedStrings, DeriveGeneric #-}
module Main where
import Checkout
import GHC.Generics (Generic)
import System.Environment (getArgs)
import System.IO
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape

data Empty = Empty deriving Generic
main :: IO ()
main = do
  [mode] <- getArgs
  hSetBuffering stdout NoBuffering
  let rev = if mode=="display-nov" then November2025 else July2026
  link <- stdio rev stdin stdout
  ((),Clean) <- withClient (standardSettings rev Stdio) link $ \client -> do
    end <- deadlineAfter 5000
    if mode `elem` ["display-jul","display-nov"] then do
      Right args <- pure (record [])
      Right hours <- pure (readText "shop.hours" args Empty)
      Right () <- withInteraction client end hours $ \owner -> do
        Snapshot _ (Offered choice) <- snapshot owner
        Just job <- authorize owner choice
        Updated <- execute job
        Snapshot h state <- snapshot owner
        case state of
          Ended (Accepted ["open 9–5"] _) -> hPutStrLn stderr "displayed"
          Ended out -> fail (show out)
          _ -> fail (show h)
      pure ()
    else do
      let decide r = do
            hPutStrLn stderr ("review "++show (roundNumber r)++" "++show (total r))
            pure $ if (mode=="decline" && roundNumber r==2) || region r/="north" || total r/=750 ||
                      currency r/="PLN" || unitPrice r/=250 || quantity r/=3 || unit r/="item" || tariff r/="v1"
                   then Reject else Approve
      (purchase,view) <- preparePurchase client end (Basket "north" 3 250)
      Just result <- runPurchase purchase (\r -> if order r==purchaseId view then decide r else pure Reject)
      hPutStrLn stderr $ case result of
        Confirmed 750 _ -> "confirmed 750"
        Reconcile {} -> "reconcile"
        SellerRefused {} -> "seller refused"
        DeclinedByBuyer {} -> "declined"
        _ -> error (show result)
  pure ()
