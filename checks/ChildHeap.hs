{-# LANGUAGE OverloadedStrings #-}
module ChildHeap where

import Control.Exception (evaluate)
import Control.Monad (unless, forM,forM_)
import qualified Data.ByteString as B
import Data.IORef
import qualified Data.Text as T
import Main (Kept(Pick),live,inspect)
import Hekate
import Hekate.Shape (textField)
import qualified Hekate.Host as H
import System.Environment (getArgs)

{-# NOINLINE retainChild #-}
retainChild :: ReviewMode -> Binding -> String -> Bool -> Int -> IO Kept
retainChild mode via source copy i = do
  let backing = T.replicate (1000000+i) "x"
      small = "xxxxxxxxxxxx"
      label = (if copy then T.copy else id) (T.take 12 backing)
      key = if source=="tool" then label else small
      field = if source=="field" then label else small
      cfg = (H.defaults July2026 via (pure 0)){H.byteLimit=1024}
  n <- evaluate (T.length backing)
  unless (n==1000000+i && T.length label==12) (fail "test input")
  Right req <- pure (readText key (textField field) "argument")
  Right pub <- pure (display small "review" (textField small))
  seen <- newIORef []
  Right svc <- H.publishInteractive via 0 pub Nothing $ \token _ -> do
    modifyIORef' seen (++[token])
    pure $ if token==Nothing then H.AskAgain "step" else H.Finish (H.Return ["accepted"])
  link <- H.fixture $ \frame@(H.Frame _ b) -> do
    H.Response c h bytes <- H.exchange svc frame
    let (a,z) = B.breakSubstring "\"type\":\"string\"" bytes
        msg = if "tools/list" `B.isInfixOf` b && not (B.null z) then a<>"\"description\":\"field\","<>z else bytes
    pure (H.Response c h msg)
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
  print (July2026,via,mode,source,storage,before-start,after-start)
  unless (before < start+5000000 && after < start+5000000) (fail "retained review buffer")
