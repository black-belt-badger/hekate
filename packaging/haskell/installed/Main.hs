module Main (main) where

import qualified Behavior
import qualified Compiler
import qualified Interactive
import System.Directory (withCurrentDirectory)

main :: IO ()
main = do
  Interactive.run
  Behavior.run
  withCurrentDirectory "probes" Compiler.run
