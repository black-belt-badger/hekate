{-# OPTIONS_GHC -Wno-type-defaults #-}
{-# LANGUAGE OverloadedStrings #-}
module Main where
import Control.Concurrent
import Control.Exception (SomeException,throwIO)
import Control.Monad (unless,forM_,replicateM,replicateM_)
import Data.IORef
import qualified Data.ByteString as B
import Hekate.Shape
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Client (Settings)
import qualified Hekate.Client as Client
import qualified Hekate.Server as Server
import Checkout
import SellerPolicy

import System.IO

basket :: Basket
basket = Basket "north" 3 250
request0 :: Request Integer
request0 = either (error . show) id (orderRequest basket)
settings :: Settings
settings = (defaults July2026 Http (pure 0)){Client.releaseGraceUs=5000000}
choose :: Interaction s a -> IO Choice
choose o = do Snapshot _ (Offered t) <- snapshot o; pure t
grant :: Interaction s a -> IO (Work s)
grant o = do t<-choose o; Just w<-authorize o t; pure w
step :: Interaction s Integer -> IO ()
step o = do Updated<-grant o >>= execute; pure ()
join :: MVar (Either SomeException a) -> IO a
join box = takeMVar box >>= either throwIO pure
-- A finite burst of real observers. All use only the public snapshot call.
occupy :: Interaction s a -> IO (IO ())
occupy o = do
  start<-newEmptyMVar
  boxes<-replicateM 256 $ do
    done<-newEmptyMVar
    _<-forkFinally (readMVar start >> replicateM_ 60 (snapshot o)) (putMVar done)
    pure done
  putMVar start ()
  threadDelay 5000
  pure (mapM_ join boxes)

closeTest :: Bool -> IO ()
closeTest cancel = do
  effects<-newIORef 0
  server<-seller Http "initial" effects
  link<-fixture (Server.exchange server)
  ((),Clean)<-withClient settings link $ \c->do
    box<-newEmptyMVar
    park<-newEmptyMVar
    exited<-newEmptyMVar
    tid<-forkFinally (withInteraction c 30000 request0 $ \o->do
      work<-grant o
      v<-watch o
      holder<-occupy o
      putMVar box (work,v,holder)
      if cancel then takeMVar park else pure ()) (\e->print (either show (const "normal") e) >> putMVar exited e)
    (work,v,holder)<-takeMVar box
    if cancel then killThread tid else pure ()
    holder
    exit<-takeMVar exited
    Observation _ (History _ before _) _<-observe v
    result<-execute work
    Observation _ h@(History _ after _) _<-observe v
    n<-readIORef effects
    unless (before==Terminated Abandoned && result==Superseded && after==Terminated Abandoned && n==0) (fail "post-exit grant")
    print ("close",cancel,either (const "exception") (const "returned") exit,before,result,after,effectEvidence h,n)
  pure ()

both :: Revision -> Binding -> Bool -> IO ()
both rev via cancel = do
  effects<-newIORef 0
  Right def<-pure (display "shop.hours" "hours" noArguments)
  Right server<-Server.publish rev via 0 def Nothing (\() -> modifyIORef' effects (+1) >> pure (Server.Return ["open"]))
  Right req<-pure (readText "shop.hours" noArguments ())
  link<-fixture (Server.exchange server)
  ((),Clean)<-withClient (defaults rev via (pure 0)) link $ \c->do
    box<-newEmptyMVar
    park<-newEmptyMVar
    exited<-newEmptyMVar
    tid<-forkFinally (withInteraction c 30000 req $ \o->do
      work<-grant o
      v<-watch o
      holder<-occupy o
      putMVar box (work,v,holder)
      if cancel then takeMVar park else pure ()) (\e->putMVar exited e)
    (work,v,holder)<-takeMVar box
    if cancel then killThread tid else pure ()
    holder
    exit<-takeMVar exited
    Observation _ (History _ before _) _<-observe v
    result<-execute work
    Observation _ h@(History _ after _) _<-observe v
    n<-readIORef effects
    unless (before==Terminated Abandoned && result==Superseded && after==Terminated Abandoned && n==0) (fail "post-exit grant")
    print ("close",rev,via,cancel,either (const "exception") (const "returned") exit,before,result,after,effectEvidence h,n)
  pure ()

settleTest :: Bool -> IO ()
settleTest cancel = do
  effects<-newIORef 0
  server<-seller Http "single" effects
  ix<-newIORef (0::Int)
  reached<-newEmptyMVar
  gate<-newEmptyMVar
  link<-fixture $ \frame->do
    i<-atomicModifyIORef' ix (\x->(x+1,x+1))
    if i==4 then putMVar reached () >> takeMVar gate >> fail "lookup lost" else Server.exchange server frame
  ((),Clean)<-withClient settings link $ \c->do
    Right ()<-withInteraction c 30000 request0 $ \o->do
      step o
      w<-grant o
      sibling<-grant o
      worker<-newEmptyMVar
      tid<-forkFinally (execute w) (putMVar worker)
      takeMVar reached
      holder<-occupy o
      if cancel then killThread tid else putMVar gate ()
      holder
      reply<-takeMVar worker
      Snapshot (History _ p _) s<-snapshot o
      let label=case s of Executing->"executing"; Offered _->"offered"; Ended _->"ended"
      Superseded<-execute sibling
      case s of Offered _ -> step o; _ -> fail "joined worker claim"
      n<-readIORef effects
      unless (p==Awaiting 1 && n==1) (fail "retry outcome")
      print ("settle",cancel,either (const "exception") show reply,p,label,n)
    pure ()
  pure ()

late :: Bool -> IO ()
late close = do
  count<-newIORef 0
  server<-seller Http "single" count
  reached<-newEmptyMVar
  go<-newEmptyMVar
  result<-newEmptyMVar
  link<-httpConnection July2026 (\_ frame@(Frame _ b)->do
    Response code hs msg<-Server.exchange server frame
    let release=if B.isInfixOf "tools/call" b then putMVar reached () >> takeMVar go else pure ()
    pure (Incoming code hs (pure (Right msg)) release)) (pure ()) (pure ())
  ((),Clean)<-withClient settings link $ \c->do
    Right saved<-withInteraction c 30000 request0 $ \o->do
      v<-watch o
      w<-grant o
      _<-forkFinally (execute w) (putMVar result)
      takeMVar reached
      Observation _ (History _ (Retiring 1) _) PendingRound<-observe v
      unless close (putMVar go () >> join result >> pure ())
      pure v
    Observation _ (History _ before _) _<-observe saved
    if close then putMVar go () >> join result >> pure () else pure ()
    Observation _ (History _ after _) disposition<-observe saved
    n<-readIORef count
    let good = case disposition of
          HandedOff 1 -> not close
          Settled (Failed Abandoned _) -> close
          _ -> False
    unless (good && n==0 && after==Terminated Abandoned) (fail "handoff after exit")
    print ("promotion",close,before,after,disposition,n)
  pure ()

race :: Int -> IO ()
race n = do
  effects<-newIORef 0
  server<-seller Http "initial" effects
  link<-fixture (Server.exchange server)
  (Right (),Clean)<-withClient settings link $ \c->withInteraction c 30000 request0 $ \o->do
    start<-newEmptyMVar
    boxes<-replicateM n $ do
      w<-grant o
      b<-newEmptyMVar
      _<-forkFinally (readMVar start >> execute w) (putMVar b)
      pure b
    putMVar start ()
    replies<-mapM join boxes
    hits<-readIORef effects
    unless (hits==1 && length (filter (==Updated) replies)==1 && length (filter (==Superseded) replies)==n-1) (fail "grant count")
    print ("race",n,length (filter (==Updated) replies),length (filter (==Superseded) replies),hits)
  pure ()
main :: IO ()
main=do
  hSetBuffering stdout LineBuffering
  forM_ [3,8,64] race
  mapM_ late [False,True]
  mapM_ closeTest [False,True]
  mapM_ settleTest [False,True]
  forM_ [November2025,July2026] $ \rev->forM_ [Stdio,Http] $ \via->mapM_ (both rev via) [False,True]
  putStrLn "PASS owner exit, claim settlement, grant races and handoff"
