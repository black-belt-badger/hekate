{-# LANGUAGE OverloadedStrings #-}
-- A public in-memory MCP exchange. In every case the business handler returns once.
module Main where

import Control.Exception
import Control.Monad (forM_,when,unless)
import Control.DeepSeq (force)
import Data.Aeson (Value(String,Number), object, (.=))
import qualified Data.ByteString.Char8 as B
import Data.IORef
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape (noArguments)
import qualified Hekate.Server as Server

data Scenario = Good | EagerStatus | DeferredStatus | EagerHead | DeferredHead | BufferedEager | BufferedStatus
              | GoodReverse | EagerReverse | DeferredReverse | DeferredReverseHead
              deriving (Show,Eq,Ord,Enum,Bounded)

data NoHead = NoHead deriving Show
instance Exception NoHead

-- A small status decoder throwing when the first token is not an integer.
statusOf :: B.ByteString -> Int
statusOf line = maybe (throw NoHead) fst (B.readInt line)

main :: IO ()
main = forM_ [Http,Stdio] $ \via -> forM_ [November2025,July2026] $ \rev ->
  forM_ [minBound..maxBound] $ \mode -> when (if via==Stdio then mode==BufferedEager || mode==BufferedStatus else rev==November2025 || mode < GoodReverse) $ do
    Right tool <- pure (display "hello" "Greeting" noArguments)
    Right requestValue <- pure (readText "hello" noArguments ())
    called <- newIORef (0::Int)
    Right service <- Server.publish rev via 0 tool Nothing $ \() ->
      modifyIORef' called (+1) >> pure (Server.Return ["accepted"])
    parentRelease <- newIORef (0::Int)
    childRelease <- newIORef (0::Int)
    controlsSent <- newIORef (0::Int)
    retained <- newIORef Nothing
    let invalid = statusOf "unknown status"
        reply = object ["jsonrpc" .= String "2.0", "id" .= (44::Int), "result" .= object []]
        release = modifyIORef' parentRelease (+1)
        post _ = do
          modifyIORef' controlsSent (+1)
          let make code = ControlPost code [] (pure (Right B.empty)) (modifyIORef' childRelease (+1))
          case mode of
            EagerReverse -> evaluate (make invalid)
            DeferredReverse -> pure (make invalid)
            DeferredReverseHead -> pure (throw NoHead)
            _ -> pure (make 202)
        open _ frame@(Frame _ raw) = do
          Response code fields bytes <- Server.exchange service frame
          let entity = pure (Right bytes)
              make c = Incoming c fields entity release
          if not (B.isInfixOf "tools/call" raw)
            then pure (Incoming code fields entity (pure ()))
            else case mode of
              EagerStatus -> evaluate (make invalid)
              DeferredStatus -> pure (make invalid)
              EagerHead -> throwIO NoHead
              DeferredHead -> pure (throw NoHead)
              Good -> pure (make code)
              _ -> pure (Interactive code fields (\respond -> respond reply >> entity) post release)
        buffered _ frame@(Frame _ raw) = do
          Response code fields bytes <- Server.exchange service frame
          statusCode <- if not (B.isInfixOf "tools/call" raw) then pure code
                        else if mode==BufferedEager then evaluate invalid else pure invalid
          pure (Response statusCode fields bytes)
    link <- if mode==BufferedStatus || mode==BufferedEager then connection rev via buffered (pure ()) (pure ())
      else httpConnection rev open (pure ()) (pure ())
    (record,Clean) <- withClient (standardSettings rev via) link $ \client -> do
      m <- newSupervisor client
      end <- deadlineAfter 5000
      let decide t = writeIORef retained (Just (retainedWatch t)) >> pure ApproveOnce
      Completed h@(History _ phase rows) answer <- supervise m end RemoteTerms requestValue decide (\_ _ -> pure ())
      Just w <- readIORef retained
      let inspect = do
            Observation _ current disposition <- observe w
            _ <- evaluate (force current)
            unless (current==h && disposition==Settled answer) (fail "watch disagreement")
      inspect
      Right () <- withReviewed client end requestValue (\_ _ -> pure ())
      inspect
      [r] <- pure [x | x<-rows,purpose x==Invoke]
      let ok = mode==Good || mode==GoodReverse
          child = mode>=GoodReverse
          known = ok || child
          expected = if ok then Nothing else Just TransportLost
          ack = if ok then Just (Right ()) else Nothing
          ctrl = Control (Number 44) (if ok then Just 202 else Nothing) expected
                         (if ok then Just Released else Nothing) True Nothing ack
      unless (phase==maybe Complete Terminated expected &&
              effectEvidence h==(if ok then Correlated else PossiblyIssued) &&
              (case answer of
                  Accepted ["accepted"] _ -> ok
                  Failed TransportLost Nothing -> not ok
                  _ -> False) &&
              not (pending r) && cause r==expected &&
              status r==(if known then Just 200 else Nothing) &&
              exchangeRelease r==(if known then Just Released else Nothing) &&
              controls r==[ctrl | child] && all ((/=Recover) . purpose) rows)
            (fail (show (via,rev,mode,h,answer)))
      pure (phase,effectEvidence h)
    counts <- mapM readIORef [called,parentRelease,controlsSent,childRelease]
    unless (counts==[1,fromEnum (mode==Good || mode>=GoodReverse),fromEnum (mode>=GoodReverse),fromEnum (mode==GoodReverse)])
      (fail (show (mode,counts)))
    print (via,rev,mode,record,counts)
