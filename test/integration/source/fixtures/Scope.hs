{-# LANGUAGE RankNTypes #-}
module Scope (cleanScope) where
import Hekate.Client.Engine
-- Test assertion for cases where shutdown must be clean.
cleanScope :: Settings -> Connection -> (forall s. Client s -> IO a) -> IO a
cleanScope cfg link use = do
  (value,Clean) <- withClient cfg link use
  pure value
