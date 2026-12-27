{-# LANGUAGE OverloadedStrings #-}
-- Only built by mutate-handoff-release.py. A disposable build exposes a lock holder
-- so the exact contention point does not depend on scheduler timing.
module Main where
import Control.Concurrent
import Control.Exception (SomeException,throwIO)
import Control.Monad (unless,when)
import Data.IORef
import System.Timeout (timeout)
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import qualified Hekate.Server as Server
import Checkout
import SellerPolicy

job :: Interaction s Integer -> IO (Work s)
job o = do
  Snapshot _ (Offered t) <- snapshot o
  Just w <- authorize o t
  pure w

hold :: Interaction s Integer -> IO (IO ())
hold o = do
  entered <- newEmptyMVar
  leave <- newEmptyMVar
  done <- newEmptyMVar
  _ <- forkFinally (holdCursor o (putMVar entered () >> takeMVar leave)) (putMVar done)
  takeMVar entered
  pure (putMVar leave () >> takeMVar done >>= either throwIO pure)

joinFree :: String -> ThreadId -> MVar (Either SomeException a) -> IO () -> IO ()
joinFree label tid joined unblock = do
  seen <- timeout 1000000 (readMVar joined)
  case seen of
    Nothing -> do
      killThread tid
      unblock
      _ <- takeMVar joined
      fail label
    Just r -> unblock >> either throwIO (const (pure ())) r

main :: IO ()
main = do
  Right req <- pure (orderRequest (Basket "north" 3 250))
  effects <- newIORef 0
  server <- seller Http "single" effects
  count <- newIORef (0::Int)
  parked <- newEmptyMVar
  resume <- newEmptyMVar
  link <- fixture $ \frame -> do
    n <- atomicModifyIORef' count (\i -> (i+1,i+1))
    when (n==4) (putMVar parked () >> takeMVar resume >> fail "lookup lost")
    Server.exchange server frame
  ((),Clean) <- withClient (defaults July2026 Http (pure 0)) link $ \c -> do
    box <- newEmptyMVar
    exited <- newEmptyMVar
    owner <- forkFinally (withInteraction c 30000 req $ \o -> do
      w <- job o
      v <- watch o
      unblock <- hold o
      putMVar box (w,v,unblock)) (putMVar exited)
    (w,v,unblock) <- takeMVar box
    joinFree "exit waits for cursor" owner exited unblock
    Superseded <- execute w
    Observation _ (History _ (Terminated Abandoned) []) _ <- observe v
    0 <- readIORef effects
    putStrLn "PASS independent closure"
    Right () <- withInteraction c 30000 req $ \o -> do
      Updated <- job o >>= execute
      old <- job o
      work <- job o
      done <- newEmptyMVar
      worker <- forkFinally (execute work) (putMVar done)
      takeMVar parked
      release <- hold o
      putMVar resume ()
      joinFree "settle waits for cursor" worker done release
      Right (PreflightFailed TransportLost) <- readMVar done
      Superseded <- execute old
      Updated <- job o >>= execute
      n <- readIORef effects
      unless (n==1) (fail "expected one effect")
      putStrLn "PASS independent claim release"
    pure ()
  pure ()
