{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Concurrent.MVar
import Control.Exception (onException, mask)
import Data.IORef
import Hekate
import Hekate.Shape (textField)
import qualified Hekate.Host as H
import System.Environment (getArgs)
import System.IO

main :: IO ()
main = do
  [version] <- getArgs
  let rev=if version=="nov" then November2025 else July2026
  hSetBuffering stderr NoBuffering
  hSetBuffering stdout NoBuffering
  release <- newEmptyMVar
  effects <- newIORef (0::Int)
  Right def <- pure (display "review" "delayed operation" (textField "step"))
  Right service <- H.publish rev Stdio 0 def Nothing $ \step -> case step of
    "work" -> do
      mask $ \restore -> (hPutStrLn stderr "waiting" >> restore (takeMVar release))
        `onException` hPutStrLn stderr "interrupted"
      modifyIORef' effects (+1)
      pure (H.Return ["applied"])
    "release" -> putMVar release () >> pure (H.Return ["resumed"])
    _ -> fail "unexpected operation"
  H.serve service stdin stdout
  n <- readIORef effects
  hPutStrLn stderr ("effects="++show n)
