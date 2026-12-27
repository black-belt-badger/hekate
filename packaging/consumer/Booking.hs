{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Concurrent
import Control.Monad (unless, when)
import GHC.Conc (listThreads,threadStatus,ThreadStatus(..),BlockReason(..))
import Control.Exception (SomeException, bracket_, try, onException, uninterruptibleMask_)
import Data.IORef
import Data.List (isInfixOf)
import Hekate.Shared
import Hekate.Shape (textField)
import qualified Hekate.Server as Server
import System.Environment (getArgs)
import System.IO
import System.Timeout (timeout)

main :: IO ()
main = do
  [version,event] <- getArgs
  owner <- myThreadId
  let rev=if version=="nov" then November2025 else July2026
  hSetBuffering stderr NoBuffering
  hSetBuffering stdout NoBuffering
  parked <- newEmptyMVar
  allow <- newEmptyMVar
  booked <- newIORef False
  interrupted <- newIORef (0::Int)
  let mark=hPutStrLn stderr
      acquire=writeIORef booked True
      -- A test-only gate defers delivery until teardown has retired the
      -- reader. Observe the sender blocked in throwTo before stopping serve.
      pending = do
        initial <- listThreads
        gate <- newEmptyMVar
        let waitFor test action = do
              statuses <- action
              unless (any test statuses) (threadDelay 1000 >> waitFor test action)
        _ <- forkIO $ do
          ok <- timeout 2000000 $ do
            waitFor (== ThreadBlocked BlockedOnException) (listThreads >>= mapM threadStatus)
            killThread owner
            waitFor (`elem` [ThreadFinished,ThreadDied]) (mapM threadStatus initial)
          putMVar gate ok
        uninterruptibleMask_ $ do
          mark "booked"
          ok <- takeMVar gate
          unless (ok == Just ()) (mark "missed gate")
      use = (if event=="pending" then pending else mark "booked") >> takeMVar parked
      abort=modifyIORef' interrupted (+1)
      unwind=(mark "releasing" >> timeout 1000000 (readMVar allow) >> writeIORef booked False) `onException` abort
  Right def <- pure (display "review" "book until released" (textField "step"))
  Right service <- Server.publish rev Stdio 0 def Nothing $ \step -> case step of
    "book" -> bracket_ acquire (unwind >> when (event=="failure") (fail "release failed")) use >> pure (Server.Return ["applied"])
    "other" -> mark "waiting" >> readMVar allow >> pure (Server.Return ["done"])
    "release" -> putMVar allow () >> pure (Server.Return ["ready"])
    _ -> fail "unexpected operation"
  result <- try (Server.serve service stdin stdout) :: IO (Either SomeException ())
  when (event=="failure") $
    unless ("suppressed stdio handler failed" `isInfixOf` show result) (fail "missing release diagnostic")
  held <- readIORef booked
  count <- readIORef interrupted
  mark (show (either (const False) (const True) result,held,count))
