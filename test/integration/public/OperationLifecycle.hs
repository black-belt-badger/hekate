{-# LANGUAGE OverloadedStrings, RankNTypes #-}
module Main where
import Control.Concurrent
import Control.Exception (finally)
import Control.Monad (unless,when,forM_,replicateM_)
import Data.IORef
import qualified Data.Aeson.KeyMap as K
import Data.Aeson (Value(..),object,(.=),encode,decodeStrict')
import qualified Data.ByteString.Lazy as L
import Hekate.Shape (noArguments)
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Client (Settings)
import qualified Hekate.Server as Server
import Checkout
import SellerPolicy

legacy :: Watch a -> IO (History,Maybe (Outcome a))
legacy v = do
  Observation _ h state <- observe v
  pure (h,case state of Settled result -> Just result; _ -> Nothing)

check :: String -> Bool -> IO ()
check label b = unless b (fail label)
pass :: String -> IO ()
pass x = putStrLn ("PASS "++x)
basket :: Basket
basket = Basket "north" 3 250
req :: Request Integer
req = either (error . show) id (orderRequest basket)
cfg :: Settings
cfg = defaults July2026 Http (pure 0)
approve :: Review -> IO Approval
approve _ = pure Approve
scope :: Client s -> (Interaction s Integer -> IO a) -> IO a
scope c use = withInteraction c 3000 req use >>= either (fail . show) pure
choice :: Interaction s a -> IO Choice
choice o = do
  Snapshot _ (Offered t) <- snapshot o
  pure t
issue :: Interaction s a -> IO ()
issue o = do
  t <- choice o
  Just w <- authorize o t
  Updated <- execute w
  pure ()
phase :: History -> Phase
phase (History _ p _) = p
run :: String -> (forall s. Client s -> IO a) -> IO (a,Int)
run mode use = do
  hits <- newIORef 0
  service <- seller Http mode hits
  link <- fixture (Server.exchange service)
  (a,Clean) <- withClient cfg link use
  (a,) <$> readIORef hits

-- Simulate loss after the accepted action, before handing anything to the UI.
lost :: Work s -> IO ()
lost job = do
  started <- newEmptyMVar
  done <- newEmptyMVar
  hold <- newEmptyMVar
  tid <- forkIO $ (execute job >>= putMVar started >> takeMVar hold) `finally` putMVar done ()
  Updated <- takeMVar started
  killThread tid
  takeMVar done
  Superseded <- execute job
  pure ()

delivery :: IO ()
delivery = do
  ((),1) <- run "triple" $ \c -> scope c $ \o -> do
    forM_ [0..3] $ \n -> do
      t <- choice o
      check "generation and pinned context" (generation t==n && choiceEpoch t==Just 0)
      scope c $ \other -> do
        Nothing <- authorize other t
        NoLongerAvailable <- refuse other t
        pure ()
      Just w <- authorize o t
      Just alias <- authorize o t
      lost w
      Superseded <- execute alias
      Nothing <- authorize o t
      NoLongerAvailable <- refuse o t
      pure ()
    Snapshot h (Ended (Accepted 750 _)) <- snapshot o
    check "three successors finish" (phase h==Complete)
  pass "1 worker loss at generations zero to three, stale aliases and foreign identity"
  forM_ [2,1,3] $ \n -> do
    (v,0) <- run "triple" $ \c -> scope c $ \o -> do
      replicateM_ (n-1) (issue o)
      t <- choice o
      v <- watch o
      Just w <- authorize o t
      lost w
      pure v
    (h,_) <- legacy v
    check (if n==2 then "nested owner cleanup" else "owner cleanup depth "++show n)
          (phase h==Terminated Abandoned)
  pass "9 cleanup reaches a published child before any next snapshot"

local :: IO ()
local = do
  hits <- newIORef 0
  service <- seller Http "single" hits
  busy <- newIORef False
  entered <- newEmptyMVar
  release <- newEmptyMVar
  clock <- newIORef 0
  link <- fixture $ \frame -> do
    pause <- atomicModifyIORef' busy (\x -> (False,x))
    when pause (putMVar entered () >> takeMVar release)
    Server.exchange service frame
  ((),Clean) <- withClient (defaults July2026 Http (readIORef clock)) link $ \c -> do
    scope c $ \o -> do
      issue o
      t <- choice o
      Just saved <- authorize o t
      writeIORef busy True
      done <- newEmptyMVar
      _ <- forkIO (scope c issue `finally` putMVar done ())
      takeMVar entered
      FailedBeforeIssue Busy _ <- checkout c 3000 basket approve
      RefusedLocally <- refuse o t
      putMVar release ()
      takeMVar done
      Superseded <- execute saved
      Snapshot h (Ended (Failed Declined Nothing)) <- snapshot o
      check "stable local refusal" (phase h==Terminated Declined)
    scope c $ \o -> do
      issue o
      t <- choice o
      writeIORef clock 3001
      RefusedLocally <- refuse o t
      pure ()
  0 <- readIORef hits
  pass "2 local refusal at capacity and past deadline, no saved work can issue"
  replicateM_ 24 $ do
    (won,hits') <- run "single" $ \c -> scope c $ \o -> do
      issue o
      t <- choice o
      Just w <- authorize o t
      gate <- newEmptyMVar
      done <- newEmptyMVar
      _ <- forkIO (readMVar gate >> execute w >>= putMVar done)
      putMVar gate ()
      won <- refuse o t
      _ <- takeMVar done
      Snapshot h _ <- snapshot o
      check "one decision" (phase h==if won==RefusedLocally then Terminated Declined else Complete)
      pure won
    check "one effect" (hits'==if won==RefusedLocally then 0 else 1)
  pass "2 simultaneous refusal and execution"

lifecycle :: IO ()
lifecycle = do
  forM_ [False,True] $ \early -> do
    ready <- newEmptyMVar
    go <- newEmptyMVar
    done <- newEmptyMVar
    (v,0) <- run "single" $ \c -> do
      _ <- forkIO $ scope c $ \o -> do
        issue o
        t <- choice o
        v <- watch o
        when early (refuse o t >>= check "early decline" . (==RefusedLocally))
        putMVar ready v
        takeMVar go
        refuse o t >>= putMVar done
      takeMVar ready
    (before,_) <- legacy v
    putMVar go ()
    NoLongerAvailable <- takeMVar done
    (after,_) <- legacy v
    check "close remains terminal" (before==after && phase after==Terminated (if early then Declined else ClosedScope))
  pass "4 closure and refusal in both orders"
  forM_ [False,True] $ \early -> do
    hits <- newIORef 0
    service <- seller Http "single" hits
    poison <- newIORef False
    let bridge _ frame = do
          Response code hs b <- Server.exchange service frame
          shouldFail <- readIORef poison
          pure (Incoming code hs (pure (Right b)) (when shouldFail (fail "release failed")))
    link <- httpConnection July2026 bridge (pure ()) (pure ())
    ((),Quarantined ReleaseFailed Clean) <- withClient cfg link $ \c -> scope c $ \o -> do
      issue o
      t <- choice o
      v <- watch o
      when early (refuse o t >>= check "early refuse" . (==RefusedLocally))
      writeIORef poison True
      scope c issue
      (before,_) <- legacy v
      NoLongerAvailable <- refuse o t
      (after,_) <- legacy v
      check "quarantine remains terminal" (before==after && phase after==Terminated (if early then Declined else ReconnectRequired))
    0 <- readIORef hits
    pure ()
  pass "4 quarantine and refusal in both orders"

classification :: IO ()
classification = do
  link <- fixture (\_ -> fail "no exchange")
  (Unavailable UnsupportedAgreement,Clean) <- withClient (defaults November2025 Http (pure 0)) link $ \c ->
    checkout c 3000 basket (\_ -> fail "no November review")
  (Unavailable (Domain _),0) <- run "initial" $ \c -> checkout c 3000 (Basket "north" 3 (-1)) (\_ -> fail "no invalid review")
  forM_ [1..5::Int] $ \n -> do
    hits <- newIORef 0
    count <- newIORef 0
    service <- seller Http "single" hits
    bad <- fixture $ \frame -> do
      i <- atomicModifyIORef' count (\x -> (x+1,x+1))
      reply <- Server.exchange service frame
      if i==n then fail "reply lost" else pure reply
    (out,Clean) <- withClient cfg bad $ \c -> checkout c 3000 basket approve
    check ("classify lost frame "++show n++" "++show out) $ case out of
      FailedBeforeIssue TransportLost h -> n<=2 && effectEvidence h==NotIssued
      Uncertain TransportLost h -> n `elem` [3,5] && effectEvidence h==PossiblyIssued
      Reconcile h TransportLost Nothing -> n==4 && effectEvidence h==Correlated
      _ -> False
    readIORef count >>= check "no replay" . (==n)
    readIORef hits >>= check "possible seller effect" . (==if n==5 then 1 else 0)
  (Reconcile _ (Domain _) (Just _),1) <- run "extra" $ \c -> checkout c 3000 basket approve
  pass "8 unsupported profile, invalid basket, each lost frame, retained mismatch"


negotiation :: IO ()
negotiation = do
  forM_ [False,True] $ \first -> do
    hits <- newIORef (0::Int)
    welcomes <- newIORef (0::Int)
    Right def <- pure (display "shop.hours" "Opening hours" noArguments)
    Right service <- Server.publish November2025 Http 0 def Nothing $ \() ->
      modifyIORef' hits (+1) >> pure (Server.Return ["open"])
    let addTask (Object t) = Object (K.insert "execution" (object ["taskSupport".=String "required"]) t)
        addTask v = v
        alter v@(Object result) = case (K.lookup "capabilities" result,K.lookup "tools" result) of
          (Just (Object caps),_) -> do
            n <- atomicModifyIORef' welcomes (\x -> (x+1,x))
            let tasks=object ["requests".=object ["tools".=object ["call".=object []]]]
            pure (if first==(n==0) then Object (K.insert "capabilities" (Object (K.insert "tasks" tasks caps)) result) else v)
          (_,Just (Array ts)) -> pure (Object (K.insert "tools" (Array (fmap addTask ts)) result))
          _ -> pure v
        alter v = pure v
        relay frame = do
          original@(Response code hs b) <- Server.exchange service frame
          case decodeStrict' b of
            Just (Object msg) | Just v <- K.lookup "result" msg -> do
              changed <- alter v
              pure (Response code hs (L.toStrict (encode (Object (K.insert "result" changed msg)))))
            _ -> pure original
        verify required (Snapshot (History _ _ rows) status') = case status' of
          Ended (Failed TaskRequired (Just _)) -> check "required withheld" (required && all ((/=Invoke).purpose) rows)
          Ended (Accepted ["open"] _) -> check "ordinary permitted" (not required)
          _ -> fail "unexpected task decision"
    link <- fixture relay
    ((),Clean) <- withClient (defaults November2025 Http (pure 0)) link $ \c -> do
      let attempt = do
            Right snap <- withInteraction c 3000 (request def () Right) $ \o -> issue o >> snapshot o
            pure snap
      attempt >>= verify first
      Server.expireSession service
      Snapshot _ (Ended (Failed SessionExpired _)) <- attempt
      attempt >>= verify (not first)
    2 <- readIORef welcomes
    1 <- readIORef hits
    pure ()
  pass "3 November changes task support in both directions after session recovery"

lateDelivery :: IO ()
lateDelivery = do
  hits <- newIORef 0
  service <- seller Http "single" hits
  reached <- newEmptyMVar
  release <- newEmptyMVar
  link <- fixture (Server.onValidated service (putMVar reached () >> takeMVar release))
  ((),Clean) <- withClient cfg link $ \c -> do
    finished <- newEmptyMVar
    v <- scope c $ \o -> do
      t <- choice o
      Just job <- authorize o t
      _ <- forkIO (execute job >>= putMVar finished)
      takeMVar reached
      InProgress <- refuse o t
      watch o
    putMVar release ()
    Updated <- takeMVar finished
    (h,_) <- legacy v
    check "cleanup after owner exit" (phase h==Terminated Abandoned)
  0 <- readIORef hits
  pass "1 and 9 late publication after owner exit"

main :: IO ()
main = delivery >> local >> lifecycle >> classification >> negotiation >> lateDelivery


checkout :: Client s -> Integer -> Basket -> (Review -> IO Approval) -> IO Resolution
checkout c end b decide = do
  (purchase,_) <- preparePurchase c end b
  Just answer <- runPurchase purchase decide
  pure answer
