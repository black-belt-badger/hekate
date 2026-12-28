{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Monad (unless, forM_)
import Data.Aeson (encode)
import qualified Data.ByteString.Lazy as L
import qualified Data.ByteString as B
import qualified Data.Text as T
import Data.Text.Encoding(encodeUtf8)
import Data.IORef
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape (noArguments,textField)
import qualified Hekate.Client as Client
import qualified Hekate.Server as Server

trial :: Revision -> Binding -> Bool -> Int -> IO ()
trial rev via missing count = do
  let key = T.replicate count "x"
      def = "queue.read"
      limit = 1024
      cfg = (defaults rev via (pure 0)){Client.byteLimit=limit}
      probe = textField key
      size hs b = B.length b + sum [ B.length (encodeUtf8 a)+B.length (encodeUtf8 v)+4 | (a,v) <- hs ]
  Right local <- pure (structured def "review" noArguments probe)
  let req = request local () Right
  calls <- newIORef (0::Int)
  biggest <- newIORef (0::Int)
  let hit = modifyIORef' calls (+1)
  Right service <- if missing then do
      Right pub <- pure (display def "review" noArguments)
      Server.publish rev via 0 pub Nothing (\() -> hit >> pure (Server.Return ["sent"]))
    else do
      Right pub <- pure (structured def "review" noArguments (textField "z"))
      Server.publish rev via 0 pub Nothing (\() -> hit >> pure (Server.Return "sent"))
  link <- fixture $ \f@(Frame h b) -> do
    r@(Response _ hs bytes) <- Server.exchange service f
    modifyIORef' biggest (maximum . (\old -> [old,size h b,size hs bytes]))
    pure r
  (answer,Clean) <- withClient cfg link $ \client -> do
    s <- newSupervisor client
    supervise s 10000 RemoteTerms req (const (fail "prompt")) (\_ _ -> fail "dispatch")
  case answer of
    NotStarted (ReviewFailure why@(SchemaConflict OutputSchema path (Just wanted) Nothing) (Just hist@(History _ (Terminated observed) _)) (Just raw)) -> do
      maxWire <- readIORef biggest
      0 <- readIORef calls
      let expectedBytes = L.length (encode wanted)
          rawBytes = L.length (encode raw)
          pathChars = maximum (0:map T.length path)
      unless (why==observed && effectEvidence hist==NotIssued && maxWire<=limit && rawBytes<fromIntegral limit) (fail "inconsistent observation")
      if missing then unless ((expectedBytes > 65536)==(count>65536)) (fail "unexpected expected size")
        else unless (path==["properties",key] && pathChars==count) (fail "unexpected difference path")
      print (rev,via,missing,count,maxWire,rawBytes,expectedBytes,pathChars,effectEvidence hist)
    _ -> fail "different result"

main :: IO ()
main = forM_ [November2025,July2026] $ \rev -> forM_ [Stdio,Http] $ \via ->
  forM_ [False,True] $ \missing -> forM_ [12,131072] (trial rev via missing)
