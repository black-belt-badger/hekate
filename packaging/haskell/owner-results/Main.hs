module Main (main) where

import qualified Data.ByteString.Char8 as B
import OwnerResults (checkResults)
import System.Environment (getArgs)
import System.Exit (die)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [path] -> B.readFile path >>= checkResults . B.lines
    _ -> die "usage: hekate-owner-results OWNER.jsonl"
