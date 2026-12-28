{-# OPTIONS_GHC -Wno-type-defaults #-}
{-# LANGUAGE OverloadedStrings #-}
module Main where
import Control.Concurrent
import Control.Exception (try,IOException)
import Control.Monad (forM_,when,unless)
import Data.IORef
import qualified Data.ByteString as B
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Client (Settings)
import Hekate.Shape
import Data.Aeson (Value(..))
import qualified Hekate.Client as Client
import qualified Hekate.Server as Server
import Checkout
import SellerPolicy

basket :: Basket
basket=Basket "north" 3 250
req :: Request Integer
req=either (error . show) id (orderRequest basket)
cfg :: Settings
cfg=defaults July2026 Http (pure 0)
getChoice :: Interaction s a -> IO Choice
getChoice o=do Snapshot _ (Offered t)<-snapshot o; pure t
permit :: Interaction s a -> IO (Work s)
permit o=do t<-getChoice o; Just w<-authorize o t; pure w
step :: Interaction s a -> IO ()
step o=do Updated<-permit o >>= execute; pure ()
describe :: History -> (Phase,Evidence,[Purpose])
describe h@(History _ p rows)=(p,effectEvidence h,map purpose rows)

scopeExit :: Purpose -> Bool -> IO ()
scopeExit barrier failed=do
  hits<-newIORef 0
  service<-seller Http "single" hits
  reached<-newEmptyMVar
  release<-newEmptyMVar
  done<-newEmptyMVar
  let pause p=when (p==barrier) (putMVar reached () >> takeMVar release)
  link<-fixture (Server.exchange service)
  ((),Clean)<-withClient (cfg{Client.beforeIssue=pause}) link $ \c -> do
    saved<-newEmptyMVar
    exited<-try (withInteraction c 3000 req $ \o->do
      when (barrier==FollowUp) (step o)
      view<-watch o
      job<-permit o
      _<-forkIO (execute job >>= putMVar done)
      takeMVar reached
      putMVar saved view
      when failed (fail "reviewer left")) :: IO (Either IOException (Either Cause ()))
    v<-takeMVar saved
    Observation _ before _<-observe v
    count<-readIORef hits
    putMVar release ()
    code<-takeMVar done
    Observation _ after _<-observe v
    n<-readIORef hits
    let (p,_,purposes)=describe after
    unless (p==Terminated Abandoned && barrier `notElem` purposes && n==0 && either (const True) (const False) exited==failed) (fail "interaction closed before reservation")
    print ("scope",barrier,either (const True) (const False) exited,describe before,count,code,describe after,n)
  pure ()

aliases :: String -> IO ()
aliases mode=do
  hits<-newIORef 0
  count<-newIORef (0::Int)
  service<-seller Http "single" hits
  parked<-newEmptyMVar
  wake<-newEmptyMVar
  link<-fixture $ \f->do
    i<-atomicModifyIORef' count (\n->(n+1,n+1))
    when (i==4 && mode=="lost") (fail "preflight")
    when (i==4 && mode=="kill") (putMVar parked () >> takeMVar wake)
    Server.exchange service f
  (Right (),Clean)<-withClient cfg link $ \c->withInteraction c 3000 req $ \o->do
    step o
    original<-getChoice o
    first<-permit o
    old<-permit o
    result<-if mode=="kill" then do
          done<-newEmptyMVar
          tid<-forkFinally (execute first) (putMVar done)
          takeMVar parked
          killThread tid
          either (const "killed") show <$> takeMVar done
        else show <$> execute first
    Snapshot h s<-snapshot o
    let same=case s of Offered k->k==original; _->False
    a<-readIORef hits
    second<-execute old
    Snapshot later _<-snapshot o
    b<-readIORef hits
    unless (second==Superseded && not same) (fail "saved grant spent after restoration")
    if mode=="normal" then unless (a==1 && b==1) (fail "normal effects") else do
      unless (a==0 && b==0 && result==if mode=="kill" then "killed" else "PreflightFailed TransportLost") (fail "restore")
      Nothing<-authorize o original
      step o
      Snapshot _ (Ended (Accepted 750 _))<-snapshot o
      1<-readIORef hits
      pure ()
    print ("alias",mode,result,describe h,same,a,second,describe later,b)
  pure ()


rotation :: Revision -> Binding -> String -> Bool -> IO ()
rotation rev via moment checked=do
  hits<-newIORef (0::Int)
  Right def<-pure (display "shop.hours" "Opening hours" noArguments)
  Right key<-pure (vendorKey "org.example/hours")
  Right extra<-pure (vendorKey "org.example/region")
  let handler ()=modifyIORef' hits (+1) >> pure (Server.Return ["open"])
      plain=request def () Right
      terms=requiring key (String "v1") (String "v1")
      regionRule=requiring extra (String "north") (String "north")
  Right selected<-pure (if checked then terms plain else Right plain)
  Left _<-pure (terms plain >>= regionRule)
  Left _<-pure (regionRule plain >>= terms)
  Left _<-pure (terms plain >>= terms)
  Right svc<-if checked
    then Server.publishChecked key (String "v1") (\v ()->v==String "v1") via 0 def Nothing (\_ ()->Server.Finish <$> handler ())
    else Server.publish rev via 0 def Nothing handler
  ctx<-newContext
  link<-fixture (Server.exchange svc)
  let barrier p=when (p==Invoke && moment=="issue") (rotate ctx)
      settings=usingContext ctx ((defaults rev via (pure 0)){Client.beforeIssue=barrier})
  (Right (),Clean)<-withClient settings link $ \client->withInteraction client 3000 selected $ \owner->do
    t<-getChoice owner
    Just 0<-pure (choiceEpoch t)
    when (moment=="review") (rotate ctx)
    Just job<-authorize owner t
    when (moment=="queued") (rotate ctx)
    Updated<-execute job
    Snapshot (History _ p rows) _<-snapshot owner
    n<-readIORef hits
    unless (if moment=="none" then p==Complete && n==1 else p==Terminated ContextChanged && n==0 && all ((/=Invoke).purpose) rows) (fail "context crossed approval")
  pure ()

watches :: IO ()
watches=do
  hits<-newIORef 0
  service<-seller Http "exact" hits
  link<-fixture (Server.exchange service)
  (Right (a,b,d),Clean)<-withClient cfg link $ \c->withInteraction c 3000 req $ \o->do
    (Snapshot _ (Offered t),a)<-snapshotAndWatch o
    Just w<-authorize o t
    Updated<-execute w
    b<-watch o
    step o
    d<-watch o
    step o
    pure (a,b,d)
  Observation i h (HandedOff 1)<-observe a
  Observation j h' (HandedOff 2)<-observe b
  Observation k _ (Settled (Accepted 750 _))<-observe d
  unless (i/=j && h==h' && map roundIndex [i,j,k]==[0,1,2]) (fail "detached generation")

purchase :: String -> IO ()
purchase mode=do
  hits<-newIORef 0
  service<-seller Http (if mode=="follow" then "single" else "initial") hits
  reached<-newEmptyMVar
  hold<-newEmptyMVar
  done<-newEmptyMVar
  count<-newIORef (0::Int)
  reviewed<-newIORef ([]::[Int])
  let relay _ frame@(Frame _ b)=do
        n<-atomicModifyIORef' count (\i->(i+1,i+1))
        when (mode=="busy" && n==1) (putMVar reached () >> takeMVar hold >> fail "stop lookup")
        when (mode=="follow" && n==4) (fail "lookup lost")
        Response code hs msg<-Server.exchange service frame
        let release=when (mode=="kill" && B.isInfixOf "tools/call" b) (putMVar reached () >> takeMVar hold)
        pure (Incoming code hs (pure (Right msg)) release)
  link<-httpConnection July2026 relay (pure ()) (pure ())
  (saved,cleanup)<-withClient (cfg{Client.releaseGraceUs=3000000}) link $ \c->do
    (action,view)<-preparePurchase c (if mode=="expired" then 0 else 3000) basket
    let decide review=do
          unless (order review==purchaseId view) (fail "purchase identity")
          modifyIORef' reviewed (++[roundNumber review])
          pure Approve
    case mode of
      "kill" -> do
        tid<-forkFinally (runPurchase action decide) (putMVar done)
        takeMVar reached
        Just (Confirmed 750 _)<-pollPurchase view
        killThread tid
        Left _<-takeMVar done
        pure ()
      "busy" -> do
        other<-newEmptyMVar
        _<-forkFinally (withInteraction c 3000 req step) (putMVar other)
        takeMVar reached
        Just (FailedBeforeIssue Busy (History _ (Terminated Abandoned) _))<-runPurchase action decide
        putMVar hold ()
        _<-takeMVar other
        pure ()
      "follow" -> do
        Just (Reconcile (History _ (Terminated Abandoned) _) TransportLost Nothing)<-runPurchase action decide
        pure ()
      "expired" -> do
        Just (Unavailable Deadline)<-runPurchase action decide
        []<-readIORef reviewed
        pure ()
      _ -> do
        Just (Confirmed 750 _)<-runPurchase action decide
        pure ()
    Nothing<-runPurchase action decide
    pure view
  n<-readIORef hits
  case (mode,cleanup) of
    ("kill",Quarantined ReleaseInterrupted Clean)->do
      Just (Confirmed 750 (History _ Complete rows))<-pollPurchase saved
      unless (n==1 && exchangeRelease (last rows)==Just ReleaseInterrupted) (fail "lost published amount")
    ("control",Clean)->unless (n==1) (fail "control")
    (_,Clean) | mode/="kill" ->unless (n==0) (fail "unexpected effect")
    _->fail "endpoint disposition"

main :: IO ()
main=do
  mapM_ aliases ["normal","lost","kill"]
  putStrLn "PASS fresh grants after lookup loss and cancellation"
  forM_ [Invoke,FollowUp] $ \p->mapM_ (scopeExit p) [False,True]
  putStrLn "PASS close wins before initial and follow-up admission"
  forM_ [Stdio,Http] $ \via->forM_ ["none","review","queued","issue"] $ \m->do
    rotation November2025 via m False
    rotation July2026 via m False
    rotation July2026 via m True
  putStrLn "PASS pinned plain and checked contexts and non-overwriting requirements"
  watches
  putStrLn "PASS detached round identity and handoff"
  mapM_ purchase ["control","kill","busy","follow","expired"]
  putStrLn "PASS purchase recovery, closed journals, expired review"
