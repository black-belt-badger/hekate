{-# LANGUAGE OverloadedStrings #-}
module Main where

import Hekate (Binding(Stdio), Revision(..), display)
import qualified Hekate.Host as Host
import Hekate.Shape (noArguments)
import System.Environment (getArgs)
import System.IO (stdin, stdout)

main :: IO ()
main = do
  rev <- getArgs >>= \args -> case args of
    ["2025-11-25"] -> pure November2025
    ["2026-07-28"] -> pure July2026
    _ -> fail "usage: red 2025-11-25|2026-07-28"
  Right tool <- pure (display "red" "Read the RGB value of red" noArguments)
  Right service <- Host.publish rev Stdio 0 tool Nothing (\() -> pure (Host.Return ["#ff0000"]))
  Host.serve service stdin stdout
