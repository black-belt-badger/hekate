{-# LANGUAGE OverloadedStrings #-}
module InstalledPeer (frame, require, decodeBytes, decodeReply, field, checkField, checkFirst, withPeer) where

import Control.Concurrent.Async (concurrently)
import Control.Concurrent.MVar
import Control.Monad (unless)
import Data.Aeson
import Data.Aeson.Decoding (toEitherValue)
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens (Tokens(..), TkRecord(..))
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as L
import Data.Text (Text)
import System.Exit (ExitCode)
import System.Process (CreateProcess)
import System.Timeout (timeout)
import Verification.Process.Interactive (Pipes, withChild)

frame :: ToJSON a => Text -> Value -> Maybe a -> B.ByteString
frame method params ident = L.toStrict (encode (object fields)) <> "\n"
  where fields = ["jsonrpc" .= String "2.0","method" .= method,"params" .= params] ++
                 maybe [] (\i -> ["id" .= i]) ident

require :: Bool -> String -> IO ()
require ok message = unless ok (fail message)

decodeBytes :: FromJSON a => B.ByteString -> IO a
decodeBytes = either fail pure . eitherDecodeStrict'

-- Inspect decoded envelope keys before conversion to a KeyMap loses duplicates.
decodeReply :: String -> B.ByteString -> IO Object
decodeReply label bytes = case bsToTokens bytes of
  TkRecordOpen fields -> collect K.empty fields
  TkErr err -> fail err
  _ -> fail ("expected " ++ label ++ " reply object")
  where
    collect obj (TkPair key tokens)
      | key == "id" && K.member key obj = fail ("duplicate " ++ label ++ " reply id")
      | otherwise = do
          (value, rest) <- either fail pure (toEitherValue tokens)
          -- Aeson's ordinary decoder keeps the first occurrence of other keys.
          collect (if K.member key obj then obj else K.insert key value obj) rest
    collect obj (TkRecordEnd trailing) = do
      require (B.all (\c -> c `elem` [' ', '\t', '\r', '\n']) trailing) ("trailing data after " ++ label ++ " reply")
      pure obj
    collect _ (TkRecordErr err) = fail err

field :: FromJSON a => Object -> Key -> IO a
field obj key = case K.lookup key obj of
  Nothing -> fail ("missing " ++ show key)
  Just v -> case fromJSON v of
    Error msg -> fail (show key ++ ": " ++ msg)
    Success a -> pure a

checkField :: (FromJSON a, Eq a, Show a) => Object -> Key -> a -> IO ()
checkField obj key expected = do
  actual <- field obj key
  require (actual == expected) (show key ++ ": expected " ++ show expected ++ ", got " ++ show actual)

checkFirst :: Object -> Key -> Key -> Text -> IO ()
checkFirst reply items key expected = do
  entries <- field reply "result" >>= flip field items
  case entries of
    x:_ -> checkField x key expected
    [] -> fail ("empty " ++ show items)

-- Start the exit deadline only after the caller sends its final request.
withPeer :: String -> Int -> CreateProcess -> (Pipes -> IO () -> IO a) -> IO (ExitCode,a)
withPeer label micros command exchange = do
  sent <- newEmptyMVar
  exited <- newEmptyMVar
  let run = withChild 60000000 command (\p -> exchange p (putMVar sent ()))
      deadline = takeMVar sent >> timeout micros (takeMVar exited) >>=
                   \done -> require (done == Just ()) (label ++ " host exceeded shutdown deadline")
  fst <$> concurrently (run <* putMVar exited ()) deadline
