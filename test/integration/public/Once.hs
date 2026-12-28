{-# LANGUAGE OverloadedStrings #-}
module Main where
import Control.Concurrent
import Data.IORef
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import qualified Hekate.Server as Server
import Checkout
import SellerPolicy
main :: IO ()
main=do
  Right req<-pure (orderRequest (Basket "north" 3 250))
  effects<-newIORef 0
  server<-seller Http "initial" effects
  lock<-newEmptyMVar
  release<-newEmptyMVar
  done<-newEmptyMVar
  first<-newIORef True
  link<-fixture $ \frame->do
    wait<-atomicModifyIORef' first (\b->(False,b))
    if wait then putMVar lock () >> takeMVar release >> fail "stop preflight" else Server.exchange server frame
  let job o=do
        Snapshot _ (Offered t)<-snapshot o
        Just w<-authorize o t
        pure w
  (Right (),Clean)<-withClient (defaults July2026 Http (pure 0)) link $ \c->
    withInteraction c 3000 req $ \o->do
      w<-job o
      _<-forkFinally (withInteraction c 3000 req (\other->job other >>= execute)) (putMVar done)
      takeMVar lock
      Contended<-execute w
      putMVar release ()
      Right (Right Updated)<-takeMVar done
      x<-execute w
      n<-readIORef effects
      print (Contended,x,n)
      if x==Superseded && n==0 then pure () else fail "same Work executed after contention"
  putStrLn "PASS single-use after contention"
