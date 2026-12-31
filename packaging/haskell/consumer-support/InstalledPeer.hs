{-# LANGUAGE OverloadedStrings #-}
module InstalledPeer (frame, require, decodeBytes, decodeReply, field, checkField, checkFirst, withPeer) where

import Control.Concurrent.Async (concurrently)
import Control.Concurrent.MVar
import Control.Monad (unless)
import Data.Aeson
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens (Tokens(..), TkRecord(..), TkArray(..))
import qualified Data.Aeson.Key as Key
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

-- Check decoded keys before Aeson collapses repeated entries in any object.
decodeReply :: String -> B.ByteString -> IO Object
decodeReply label bytes = case bsToTokens bytes of
  TkRecordOpen fields -> either fail (const (decodeBytes bytes)) (record K.empty fields)
  TkErr err -> fail err
  _ -> fail ("expected " ++ label ++ " reply object")
  where
    record seen (TkPair key tokens)
      | K.member key seen = Left ("duplicate " ++ label ++ " reply " ++ Key.toString key)
      | otherwise = next tokens >>= record (K.insert key () seen)
    record _ (TkRecordEnd rest) = Right rest
    record _ (TkRecordErr err) = Left err

    array (TkItem tokens) = next tokens >>= array
    array (TkArrayEnd rest) = Right rest
    array (TkArrayErr err) = Left err

    next :: Tokens a String -> Either String a
    next (TkRecordOpen fields) = record K.empty fields
    next (TkArrayOpen items) = array items
    next (TkLit _ rest) = Right rest
    next (TkText _ rest) = Right rest
    next (TkNumber _ rest) = Right rest
    next (TkErr err) = Left err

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
