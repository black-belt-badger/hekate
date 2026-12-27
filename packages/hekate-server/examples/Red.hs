{-# LANGUAGE OverloadedStrings #-}
module Main where

import Hekate.Shared (Binding(Stdio), Revision(..), display)
import qualified Hekate.Server as Server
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
  Right service <- Server.publish rev Stdio 0 tool Nothing (\() -> pure (Server.Return ["#ff0000"]))
  Server.serve service stdin stdout
