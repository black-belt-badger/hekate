{-# LANGUAGE OverloadedStrings #-}
module ChildHeap where

import Control.Exception (evaluate)
import Control.Monad (unless, forM,forM_)
import qualified Data.ByteString as B
import Data.IORef
import qualified Data.Text as T
import Main (Kept(Pick),live,inspect)
import HeapDelta (liveDelta)
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape (textField)
import qualified Hekate.Client as Client
import qualified Hekate.Server as Server
import System.Environment (getArgs)

{-# NOINLINE retainChild #-}
retainChild :: ReviewMode -> Binding -> String -> Bool -> Int -> IO Kept
retainChild mode via source copy i = do
  let backing = T.replicate (1000000+i) "x"
      small = "xxxxxxxxxxxx"
      label = (if copy then T.copy else id) (T.take 12 backing)
      key = if source=="tool" then label else small
      field = if source=="field" then label else small
      cfg = (defaults July2026 via (pure 0)){Client.byteLimit=1024}
  n <- evaluate (T.length backing)
  unless (n==1000000+i && T.length label==12) (fail "test input")
  Right req <- pure (readText key (textField field) "argument")
  Right pub <- pure (display small "review" (textField small))
  seen <- newIORef []
  Right svc <- Server.publishInteractive via 0 pub Nothing $ \token _ -> do
    modifyIORef' seen (++[token])
    pure $ if token==Nothing then Server.AskAgain "step" else Server.Finish (Server.Return ["accepted"])
  link <- fixture $ \frame@(Frame _ b) -> do
    Response c h bytes <- Server.exchange svc frame
    let (a,z) = B.breakSubstring "\"type\":\"string\"" bytes
        msg = if "tools/list" `B.isInfixOf` b && not (B.null z) then a<>"\"description\":\"field\","<>z else bytes
    pure (Response c h msg)
  saved <- newIORef Nothing
  (answer,Clean) <- withClient cfg link $ \client -> do
    s <- newSupervisor client
    let ask t = do
          let choice = offeredChoice t
          case generation choice of
            0 -> unless ((proposal choice==Nothing)==(mode==LocalTerms)) (fail "initial review")
            1 -> do
              Just o <- pure (proposal choice)
              unless (fieldDescriptions o==[(small,"field")] && offerName o==small) (fail "missing child review")
              value <- evaluate (Pick choice)
              writeIORef saved (Just value)
            _ -> fail "extra turn"
          pure ApproveOnce
    supervise s 10000 mode req ask (\_ _ -> pure ())
  Completed h (Accepted ["accepted"] _) <- pure answer
  unless (effectEvidence h==Correlated) (fail "uncorrelated")
  [Nothing,Just "step"] <- readIORef seen
  Just item <- readIORef saved
  pure item

main :: IO ()
main = do
  [m,v,source,storage] <- getArgs
  let mode=if m=="local" then LocalTerms else RemoteTerms
      via=if v=="HTTP" then Http else Stdio
      copy=storage=="copy"
  start <- live
  kept <- forM [1..48] (retainChild mode via source copy)
  before <- live
  forM_ kept inspect
  after <- live
  forM_ kept inspect
  print (July2026,via,mode,source,storage,liveDelta start before,liveDelta start after)
  unless (before < start+5000000 && after < start+5000000) (fail "retained review buffer")
