{-# LANGUAGE OverloadedStrings #-}
-- A scoped adapter whose release is still in progress when the owner leaves.
-- Run on the installed public package only.
module Main where
import Control.Concurrent
import Control.Monad (unless, forM_)
import qualified Data.ByteString.Char8 as B
import Data.IORef
import Hekate
import qualified Hekate.Host as H
import Hekate.Shape (noArguments)
import System.Timeout (timeout)

main :: IO ()
main = forM_ [November2025,July2026] $ \rev ->
  forM_ [(a,b,c) | a <- [False,True], b <- [False,True], c <- [False,True]] $ \(badR,badS,badD) -> do
    trace <- newIORef ([]::[String])
    waiting <- newEmptyMVar
    stopped <- newEmptyMVar
    resume <- newEmptyMVar
    done <- newEmptyMVar
    Right def <- pure (display "status" "read status" noArguments)
    Right req <- pure (readText "status" noArguments ())
    Right svc <- H.publish rev Http 0 def Nothing (\() -> pure (H.Return ["accepted"]))
    let note msg = atomicModifyIORef' trace (\xs -> (xs++[msg],()))
        finish bad name = pure (if bad then error name else ())
        stop = note "stop" >> putMVar stopped () >> finish badS "stop"
        dispose = note "dispose" >> finish badD "dispose"
        release = do
          note "start release"
          putMVar waiting ()
          takeMVar resume
          note "finish release"
          finish badR "release"
        send _ f@(H.Frame _ raw) = do
          H.Response code fields bytes <- H.exchange svc f
          pure (H.Incoming code fields (pure (Right bytes))
                (if "tools/call" `B.isInfixOf` raw then release else pure ()))
    conn <- H.httpConnection rev send stop dispose
    let cfg = (standardSettings rev Http){H.closeGraceUs=10000,H.releaseGraceUs=5000000}
    ((),Pending ticket) <- withClient cfg conn $ \client -> do
      s <- newSupervisor client
      end <- deadlineAfter 10000
      let action = supervise s end RemoteTerms req (const (pure ApproveOnce)) (\_ _ -> pure ())
      _ <- forkFinally action (putMVar done)
      takeMVar waiting
    takeMVar stopped
    Nothing <- timeout 10000 (awaitCompletion ticket)
    prior <- readIORef trace
    unless (prior==["start release","stop"]) (fail (show prior))
    putMVar resume ()
    Right (Completed (History _ Complete rows) (Accepted ["accepted"] _)) <- takeMVar done
    let shutdown = case (badS,badD) of
          (False,False) -> Clean
          (False,True) -> DisposalFailed
          (True,False) -> StopFailed
          (True,True) -> BothFailed
        expected = if badR then Quarantined ReleaseFailed shutdown else shutdown
        retirement = if badR then ReleaseFailed else Released
    [r] <- pure [x | x <- rows, purpose x==Invoke]
    settled <- awaitCompletion ticket
    later <- awaitCompletion (completion conn)
    events <- readIORef trace
    unless (events==prior++["finish release","dispose"] && exchangeRelease r==Just retirement
            && show settled==show expected && show later==show expected) (fail (show (events,rows,settled)))
    print (rev,(badR,badS,badD),events,exchangeRelease r,settled)
