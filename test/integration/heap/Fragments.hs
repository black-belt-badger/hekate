{-# LANGUAGE OverloadedStrings #-}
-- Call the host parser directly. Measure allocation, not resident memory.
module Main where
import Control.Exception (evaluate)
import Control.Monad (forM_,unless)
import Data.Aeson (object,(.=))
import qualified Data.ByteString as B
import qualified Data.ByteString.Base64 as Base64
import Data.IORef
import Data.Text.Encoding (decodeUtf8)
import GHC.Stats
import System.Mem
import qualified Stream
import Hekate.Contract (Revision(..))
main :: IO ()
main = do
  let payload = "{\"jsonrpc\":\"2.0\",\n\"id\":1,\"result\":{}}"
      body = "id: init\r\ndata:\r\n\r\ndata: {\"jsonrpc\":\"2.0\",\r\ndata: \"id\":1,\"result\":{}}\r\n\r\n"
  forM_ [body, B.filter (/=13) body, B.filter (/=10) body] $ \sample ->
    forM_ [B.empty,B.pack [239,187,191]] $ \prefix -> splits payload (prefix <> sample <> ": trailing comment\n\n")
  measure

splits :: B.ByteString -> B.ByteString -> IO ()
splits payload contents = do
  forM_ [0..B.length contents] $ \i -> do
    let (a,b) = B.splitAt i contents
    source <- newIORef (filter (not . B.null) [a,b])
    let feed = do
          xs <- readIORef source
          case xs of
            [] -> fail "read past completion"
            y:ys -> writeIORef source ys >> pure (Just (object ["chunk".=decodeUtf8 (Base64.encode y)]))
    actual <- Stream.events November2025 (Just 1) feed
    unless (actual==payload) (fail ("split "++show i))
  putStrLn ("PASS November priming and multiline data across "++show (B.length contents+1)++" splits")

measure :: IO ()
measure = forM_ [8192,16384,32768,61440] $ \n -> forM_ [1024,1] $ \width -> do
  let payload = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"text\":\"" <> B.replicate n 97 <> "\"}}"
      event = "data: " <> payload <> "\n\n"
  _ <- evaluate (B.length event)
  cell <- newIORef event
  let packet = do
        b <- atomicModifyIORef' cell $ \allBytes -> let (front,rest) = B.splitAt width allBytes in (rest,front)
        if B.null b then fail "unexpected end" else pure (Just (object ["chunk".=decodeUtf8 (Base64.encode b)]))
  performMajorGC
  before <- allocated_bytes <$> getRTSStats
  body <- Stream.events July2026 (Just 1) packet
  unless (body==payload) (fail "different event")
  performMajorGC
  after <- allocated_bytes <$> getRTSStats
  print (n,width,after-before)
  unless (after-before < fromIntegral n * 4000 + 1000000) (fail "fragment allocation budget")
