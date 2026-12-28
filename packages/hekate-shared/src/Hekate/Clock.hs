module Hekate.Clock (deadlineAfter) where

import GHC.Clock (getMonotonicTimeNSec)

monotonicMs :: IO Integer
monotonicMs = (`div` 1000000) . toInteger <$> getMonotonicTimeNSec

deadlineAfter :: Integer -> IO Integer
deadlineAfter ms = (+ms) <$> monotonicMs
