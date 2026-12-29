{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Exception (evaluate)
import Control.Monad (unless, forM,forM_)
import Data.Aeson (Value, encode)
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.IORef
import qualified Data.Text as T
import Data.Word (Word64)
import GHC.Stats
import System.Environment (getArgs)
import System.Mem (performMajorGC)
import HeapDelta (liveDelta)
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape (textField)
import qualified Hekate.Client as Client
import qualified Hekate.Server as Server

data Kept = Pick !Choice | Description !Declaration | Raw !Value | Log !History | View !(Watch [T.Text])

live :: IO Word64
live = performMajorGC >> (gcdetails_live_bytes . gc <$> getRTSStats)

{-# NOINLINE retain #-}
retain :: Revision -> Binding -> String -> String -> Bool -> Int -> IO Kept
retain rev via what source copied i = do
  let backing = T.replicate (1000000+i) "x"
      small = "xxxxxxxxxxxx"
      label = (if copied then T.copy else id) (T.take 12 backing)
      key = if source=="tool" then label else small
      field = if source=="field" then label else small
      cfg = (defaults rev via (pure 0)){Client.byteLimit=1024}
  n <- evaluate (T.length backing)
  unless (n==1000000+i && T.length label==12) (fail "test input")
  -- Only the caller's key, never the independent publisher, shares the buffer.
  Right req <- pure (readText key (textField field) "argument")
  Right pub <- pure (display small "review" (textField small))
  Right svc <- Server.publish rev via 0 pub Nothing (\_ -> pure (Server.Return ["accepted"]))
  let attach body =
        let (prefix,suffix) = B.breakSubstring "\"type\":\"string\"" body
        in if B.null suffix then body else prefix<>"\"description\":\"field\","<>suffix
  link <- fixture $ \frame@(Frame _ b) -> do
    Response c h bytes <- Server.exchange svc frame
    pure (Response c h (if "tools/list" `B.isInfixOf` b then attach bytes else bytes))
  saved <- newIORef Nothing
  (answer,Clean) <- withClient cfg link $ \client -> do
    s <- newSupervisor client
    let ask t = do
          Just decl <- pure (selectedTool t)
          let choice = offeredChoice t
          Just o <- pure (proposal choice)
          unless (advertised decl==o && fieldDescriptions o==[(small,"field")] && offerName o==small) (fail "not reviewed")
          item <- evaluate $ case what of
            "choice" -> Pick choice
            "declaration" -> Description decl
            "raw" -> Raw (toolDeclaration decl)
            "watch" -> View (retainedWatch t)
            "history" -> Log (preparationHistory decl)
            _ -> error "unknown mode"
          writeIORef saved (Just item)
          pure ApproveOnce
    supervise s 10000 RemoteTerms req ask (\_ _ -> pure ())
  Completed h (Accepted ["accepted"] _) <- pure answer
  unless (effectEvidence h==Correlated) (fail "missing accepted call")
  Just item <- readIORef saved
  pure item

inspect :: Kept -> IO ()
inspect (Pick c) = do
  Just o <- pure (proposal c)
  inspectOffer o
inspect (Description d) = inspectOffer (advertised d)
inspect (Raw v) = unless (L.length (encode v)<1024) (fail "large advertisement")
inspect (Log h) = unless (effectEvidence h==NotIssued) (fail "wrong history")
inspect (View v) = do
  Observation _ _ (Settled (Accepted ["accepted"] _)) <- observe v
  pure ()

inspectOffer :: Offer -> IO ()
inspectOffer o = unless (offerName o=="xxxxxxxxxxxx" && fieldDescriptions o==[("xxxxxxxxxxxx","field")]) (fail "different keys")

main :: IO ()
main = do
  [r,v,kind,source,storage] <- getArgs
  let rev=if r=="July" then July2026 else November2025
      via=if v=="HTTP" then Http else Stdio
      copy=storage=="copy"
  start <- live
  kept <- forM [1..48] (retain rev via kind source copy)
  before <- live
  forM_ kept inspect
  after <- live
  forM_ kept inspect
  print (rev,via,kind,source,storage,liveDelta start before,liveDelta start after)
  unless (before < start+5000000 && after < start+5000000) (fail "retained review buffer")
