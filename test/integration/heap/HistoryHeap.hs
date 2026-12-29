{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Exception (evaluate)
import Control.Monad (unless, forM,forM_)
import Data.Aeson (encode)
import qualified Data.ByteString.Lazy as L
import qualified Data.Text as T
import Data.Word (Word64)
import GHC.Stats
import System.Environment (getArgs)
import System.Mem (performMajorGC)
import HeapDelta (liveDelta)
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape (noArguments,textField)
import qualified Hekate.Client as Client
import qualified Hekate.Server as Server

live :: IO Word64
live = performMajorGC >> (gcdetails_live_bytes . gc <$> getRTSStats)

{-# NOINLINE retain #-}
retain :: Revision -> Binding -> Bool -> Bool -> Int -> IO History
retain rev via missing copied i = do
  let backing = T.replicate (1000000 + i) "x"
      key0 = T.take 12 backing
      key = if copied then T.copy key0 else key0
      def = "queue.read"
      cfg = (defaults rev via (pure 0)){Client.byteLimit=1024}
  n <- evaluate (T.length backing)
  unless (n==1000000+i && T.length key==12) (fail "test input")
  Right local <- pure (structured def "review" noArguments (textField key))
  let req = request local () Right
  Right service <- if missing then do
      Right pub <- pure (display def "review" noArguments)
      Server.publish rev via 0 pub Nothing (\() -> fail "issued")
    else do
      Right pub <- pure (structured def "review" noArguments (textField "z"))
      Server.publish rev via 0 pub Nothing (\() -> fail "issued")
  link <- fixture (Server.exchange service)
  (answer,Clean) <- withClient cfg link $ \client -> do
    s <- newSupervisor client
    supervise s 10000 RemoteTerms req (const (fail "prompt")) (\_ _ -> fail "dispatch")
  case answer of
    NotStarted (ReviewFailure why (Just h@(History _ (Terminated observed) _)) (Just _)) -> do
      unless (why==observed && effectEvidence h==NotIssued) (fail "inconsistent observation")
      evaluate h
    _ -> fail "different result"

inspect :: Bool -> History -> IO ()
inspect missing (History _ (Terminated (SchemaConflict OutputSchema path (Just value) Nothing)) _) = do
  let size=L.length (encode value)
  unless (if missing then null path && size==122 else path==["properties","xxxxxxxxxxxx"] && size==17) (fail "unexpected difference")
inspect _ _ = fail "wrong history"

main :: IO ()
main = do
  [r,v,kind,storage] <- getArgs
  let rev=if r=="July" then July2026 else November2025
      via=if v=="HTTP" then Http else Stdio
      missing=kind=="schema"
      copy=storage=="copy"
  start <- live
  kept <- forM [1..48] (retain rev via missing copy)
  before <- live
  forM_ kept (inspect missing)
  after <- live
  forM_ kept (inspect missing)
  print (rev,via,kind,storage,start,before,after,liveDelta start before,liveDelta start after)
  unless (before < start+5000000 && after < start+5000000) (fail "retained schema buffers")
