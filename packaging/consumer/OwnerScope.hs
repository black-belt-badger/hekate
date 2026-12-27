{-# LANGUAGE OverloadedStrings #-}
-- A local pool encloses serve. The resource must be returned before the pool closes.
module Main where

import Control.Concurrent
import Control.Exception (SomeException,bracket_,fromException,AsyncException(..))
import Control.Monad (unless,when)
import Data.IORef
import Hekate.Shared
import Hekate.Shape (textField)
import qualified Hekate.Server as Server
import System.Environment (getArgs)
import System.IO

main :: IO ()
main = do
  [version,scenario] <- getArgs
  let rev=if version=="nov" then November2025 else July2026
  hSetBuffering stderr NoBuffering
  hSetBuffering stdout NoBuffering
  pool <- newIORef False
  held <- newIORef False
  inUse <- newEmptyMVar
  stalled <- newEmptyMVar
  releasing <- newEmptyMVar
  returned <- newEmptyMVar
  ownerDone <- newEmptyMVar
  let open = writeIORef pool True
      close = writeIORef pool False
      obtain = writeIORef held True
      hold = putMVar inUse () >> takeMVar stalled
      release = do
        putMVar releasing ()
        -- Simulate bounded, interruptible release work independent of
        -- the enclosing resource. No wait on the host or its caller.
        threadDelay 300000
        available <- readIORef pool
        when available (writeIORef held False)
        putMVar returned available
        when (scenario == "truncatedFail") (fail "release failed")
  Right def <- pure (display "reservation" "use pool" (textField "step"))
  Right service <- Server.publish rev Stdio 0 def Nothing $ \_ ->
      bracket_ obtain release hold >> pure (Server.Return ["applied"])
  owner <- forkFinally (bracket_ open close (Server.serve service stdin stdout)) (putMVar ownerDone)
  takeMVar inUse
  hPutStrLn stderr "booked"
  when (scenario `elem` ["single","double","distinct"]) (killThread owner)
  takeMVar releasing
  when (scenario `elem` ["double","truncatedThenInterrupt","noticeThenInterrupt","truncatedTwice","truncatedFail"]) (killThread owner)
  when (scenario `elem` ["distinct","truncatedTwice"]) (throwTo owner UserInterrupt)
  outcome <- takeMVar ownerDone
  workerReturned <- takeMVar returned
  outstanding <- readIORef held
  let killed = either (\e -> fromException e==Just ThreadKilled) (const False) (outcome :: Either SomeException ())
  unless (killed == (scenario/="truncated")) (fail ("unexpected host result: "++show outcome))
  unless (workerReturned && not outstanding) (fail "serve outlived its resource owner")
  hPutStrLn stderr (show (killed,workerReturned,outstanding))
