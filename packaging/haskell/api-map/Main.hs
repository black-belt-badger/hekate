module Main (main) where

import qualified Data.Text as T
import Installed
import Interfaces (checkInterfaces)
import Probes (externalProbes)
import System.Directory (canonicalizePath)
import System.Environment (getArgs)
import System.Exit (die)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [tagArg, workArg, storeArg, outArg] -> do
      tag <- canonicalizePath tagArg
      work <- canonicalizePath workArg
      store <- canonicalizePath storeArg
      out <- canonicalizePath outArg
      version <- T.unpack . T.strip <$> capture "ghc" ["--numeric-version"]
      let original = importProject work version
          load = installedProject work out version
      joint <- load "joint"
      checkInterfaces work store out version original joint
      externalProbes tag work store out original joint load
    _ -> die "usage: hekate-api-map TAG WORK STORE OUT"
