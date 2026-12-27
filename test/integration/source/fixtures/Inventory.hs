{-# LANGUAGE OverloadedStrings, DeriveAnyClass #-}
-- Compiled in a separate directory against the registered public modules.
module Main where

import Control.DeepSeq (NFData)
import Control.Monad (unless)
import Data.IORef
import Data.Text (Text)
import GHC.Generics (Generic)
import Hekate.Client.Engine
import Hekate.Contract
import qualified Hekate.Server.Engine as Server

data Reservation = Reservation {sku :: Text, quantity :: Portable} deriving (Generic,NFData)
data Stock = Stock {remaining :: Portable} deriving Generic

origin :: Cause -> String
origin OutputFailure{} = "output"
origin Domain{} = "application"
origin RefinementException = "callback"
origin _ = "other"

main :: IO ()
main = do
  unless (map origin [OutputFailure [] "x",Domain "x",RefinementException] == ["output","application","callback"]) (fail "origin")
  let checked = either (fail . show) pure
  i <- checked (record ["sku","quantity"])
  o <- checked (record ["remaining"])
  reserve <- checked (tool "stock.reserve" "Reserve from local inventory" i o)
  stock <- newIORef (12::Integer)
  let handler _ (Reservation key n)
        | key /= "tea" || integer n <= 0 = pure (Server.Refuse "invalid reservation")
        | otherwise = atomicModifyIORef' stock $ \available ->
            let rest = available - integer n
            in case portable rest of
              Right count | rest >= 0 -> (rest,Server.Return (Stock count))
              _ -> (available,Server.Refuse "out of stock")
      inspect (Stock n) = Right (integer n)
  service <- Server.prepare July2026 Stdio 0 reserve Nothing handler >>= checked
  link <- fixture (Server.exchange service)
  ((),Clean) <- withClient (standardSettings July2026 Stdio) link $ \client -> do
    let takeStock n = do
          amount <- checked (portable n)
          run <- newRun client
          end <- deadlineAfter 1000
          finish <$> invoke run end reserve inspect (Reservation "tea" amount)
    first <- takeStock 5
    denied <- takeStock 9
    final <- readIORef stock
    unless (case (first,denied) of
      (Finished _ (Accepted 7 _),Finished _ (Refused _)) -> final == 7
      _ -> False) (fail "inventory changed on refusal")
    putStrLn "PASS installed-package inventory consumer and refusal"
  link2 <- fixture (Server.exchange service)
  deadline <- deadlineAfter 1500
  one <- checked (portable 1)
  call <- prepareCall (standardSettings July2026 Stdio) link2 deadline reserve inspect (Reservation "tea" one)
  let view = observer call
  Nothing <- callHistory view
  (Finished _ (Accepted 6 _),Clean) <- execute call
  Just (Finished h (Accepted 6 _)) <- pollResult view
  Just trace <- callHistory view
  unless (h==trace && effectEvidence h==Correlated) (fail "incomplete observer")
  putStrLn "PASS installed-package observer"
  pure ()
