module Main (main) where

import Archive (packageFiles, unpack)
import Data.Aeson (encode)
import qualified Data.ByteString.Lazy.Char8 as L
import System.Directory (getCurrentDirectory)
import System.Environment (getArgs)
import System.Exit (die)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [record, name, destination] -> do
      packageFiles record
      root <- getCurrentDirectory
      unpack root record name destination >>= L.putStrLn . encode
    _ -> die "usage: hekate-unpack RECORD PACKAGE NEW-DIRECTORY"
