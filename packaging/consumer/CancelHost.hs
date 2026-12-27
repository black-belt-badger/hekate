{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Concurrent.MVar
import Control.Exception (onException, mask)
import Data.IORef
import Hekate.Shared
import Hekate.Shape (textField)
import qualified Hekate.Server as Server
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
  Right service <- Server.publish rev Stdio 0 def Nothing $ \step -> case step of
    "work" -> do
      mask $ \restore -> (hPutStrLn stderr "waiting" >> restore (takeMVar release))
        `onException` hPutStrLn stderr "interrupted"
      modifyIORef' effects (+1)
      pure (Server.Return ["applied"])
    "release" -> putMVar release () >> pure (Server.Return ["resumed"])
    _ -> fail "unexpected operation"
  Server.serve service stdin stdout
  n <- readIORef effects
  hPutStrLn stderr ("effects="++show n)
