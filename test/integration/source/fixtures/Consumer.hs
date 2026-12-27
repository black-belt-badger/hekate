{-# LANGUAGE OverloadedStrings #-}
-- The consumer has no dependency on the service's record types.
module Consumer where

import Data.Text (Text)
import GHC.Generics (Generic)
import Hekate.Contract
import Hekate.Client.Engine

data Basket = Basket { region :: Text, units :: Portable } deriving Generic
data Money = Money { currency :: Text, cents :: Portable } deriving Generic

quote :: Either Text (Tool Basket Money)
quote = do
  i <- record ["region","units"]
  o <- record ["currency","cents"]
  tool "shop.quote" "Price for the shopping basket" i o

pln :: Money -> Either Text Integer
pln (Money "PLN" n) = Right (integer n)
pln _ = Left "unexpected currency"

start :: Client s -> Integer -> Text -> IO (Round s Integer)
start client deadline area = do
  t <- either (fail . show) pure quote
  count <- either (fail . show) pure (portable 3)
  run <- newRun client
  invoke run deadline t pln (Basket area count)
