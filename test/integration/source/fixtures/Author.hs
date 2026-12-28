{-# LANGUAGE OverloadedStrings, DeriveAnyClass #-}
module Author (service,observedService,serviceWithClock) where

import Control.Concurrent (threadDelay)
import Control.Exception (mask_)
import Control.DeepSeq (NFData,deepseq)
import Data.IORef
import Data.Text (Text)
import qualified Data.Text as T
import GHC.Clock (getMonotonicTimeNSec)
import GHC.Generics (Generic)
import Hekate.Contract
import Hekate.Server.Engine
import Hekate.Wire (Binding(..))

data Order = Order { units :: Portable, region :: Text } deriving (Generic,NFData)
data Price = Price { cents :: Portable, currency :: Text } deriving (Generic)

service :: Revision -> Binding -> Int -> Text -> IORef Int -> IO Service
service rev binding ttl mirror effects = fst <$> observedService rev binding ttl mirror effects

-- Keep only the sixteen most recent committed attempt IDs.
observedService :: Revision -> Binding -> Int -> Text -> IORef Int -> IO (Service,IO (Integer,[Integer]))
observedService = serviceWithClock (fmap ((`div` 1000000) . toInteger) getMonotonicTimeNSec) 60000

serviceWithClock :: IO Integer -> Integer -> Revision -> Binding -> Int -> Text -> IORef Int -> IO (Service,IO (Integer,[Integer]))
serviceWithClock clock lifetime rev binding ttl mirror effects = do
  if lifetime <= 0 then fail "reservation lifetime" else pure ()
  let get x = either (fail . show) pure x
  i <- get (record ["units","region"])
  o <- get (record ["cents","currency"])
  t <- get (tool "shop.quote" "Total in PLN minor units" i o)
  reserved <- newIORef (0::Integer,[])
  attempts <- newIORef (0::Integer,[])
  let handle token order@(Order _ area) = do
        ident <- atomicModifyIORef' attempts (\(k,ids) -> ((k+1,ids),k+1))
        if area == "slow" then threadDelay 500000 else pure ()
        tick <- clock
        decide tick ident token order
      decide tick ident token (Order n area)
        | integer n <= 0 = pure (Refuse "Quantity must be positive")
        | area == "wait" && rev == July2026 && token == Nothing =
            atomicModifyIORef' reserved $ \(seqNo,previous) ->
              let entries = filter (\(_,(_,untilAt)) -> tick < untilAt) previous
                  fresh = "opaque-step-" <> T.pack (show (seqNo+1))
              in if length entries >= 16 then ((seqNo,entries),Refuse "No reservation slots")
                 else ((seqNo+1,(fresh,(n,tick+lifetime)):entries),AskAgain fresh)
        | Just key <- token = do
            won <- atomicModifyIORef' reserved $ \(seqNo,previous) ->
              let entries = filter (\(_,(_,untilAt)) -> tick < untilAt) previous
              in if area == "wait" && rev == July2026 && fmap fst (lookup key entries) == Just n
              then ((seqNo,filter ((/=key) . fst) entries),True) else ((seqNo,entries),False)
            if won then price ident n area else pure (Refuse "Expired or mismatched step")
        | otherwise = price ident n area
      price ident n area = case portable (250 * integer n) of
        Left e -> pure (Refuse e)
        Right result -> mask_ $ do
          atomicModifyIORef' attempts (\(k,ids) -> let kept = take 16 (ident:ids) in kept `deepseq` ((k,kept),()))
          atomicModifyIORef' effects (\k -> (k+1,()))
          pure (Return (Price result (if area == "wrong-unit" then "USD" else "PLN")))
  svc <- prepare rev binding ttl t (Just ("region",mirror)) handle >>= get

  pure (svc,readIORef attempts)
