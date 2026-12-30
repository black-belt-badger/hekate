{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Concurrent.Async (concurrently)
import Control.Concurrent.MVar
import Control.Monad (forM_, unless)
import Data.Aeson
import Data.Aeson.Decoding (toEitherValue)
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens (Tokens(..), TkRecord(..))
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as L
import Data.List (sort)
import Data.Text (Text)
import System.Environment (getArgs)
import System.Exit (ExitCode(..), die)
import System.IO (hFlush, stdout)
import System.Process (proc)
import System.Timeout (timeout)
import Verification.Process.Interactive

data Mode = NoRetry | Delayed | Valid | Batch | NoBad | Between deriving (Eq)
modes :: [(Mode, String, Int)]
modes = [(NoRetry,"noRetry",2),(Delayed,"delayed",2),(Valid,"valid",2),
         (Batch,"batch",8),(NoBad,"noBad",8),(Between,"between",8)]

frame :: Text -> Value -> Maybe Int -> B.ByteString
frame method params ident = L.toStrict (encode (object fields)) <> "\n"
  where fields = ["jsonrpc" .= String "2.0","method" .= method,"params" .= params] ++
                 maybe [] (\i -> ["id" .= i]) ident

require :: Bool -> String -> IO ()
require ok message = unless ok (fail message)

decodeBytes :: FromJSON a => B.ByteString -> IO a
decodeBytes = either fail pure . eitherDecodeStrict'

-- Inspect decoded envelope keys before conversion to a KeyMap loses duplicates.
decodeReply :: B.ByteString -> IO Object
decodeReply bytes = case bsToTokens bytes of
  TkRecordOpen fields -> collect K.empty fields
  TkErr err -> fail err
  _ -> fail "expected readiness reply object"
  where
    collect obj (TkPair key tokens)
      | key == "id" && K.member key obj = fail "duplicate readiness reply id"
      | otherwise = do
          (value, rest) <- either fail pure (toEitherValue tokens)
          -- Aeson's ordinary decoder keeps the first occurrence of other keys.
          collect (if K.member key obj then obj else K.insert key value obj) rest
    collect obj (TkRecordEnd trailing) = do
      require (B.all (\c -> c `elem` [' ', '\t', '\r', '\n']) trailing) "trailing data after readiness reply"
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

denied :: Object -> IO ()
denied reply = field reply "error" >>= \e -> checkField e "code" (-32600 :: Int)

exchange :: Mode -> Pipes -> MVar () -> IO ([Object], B.ByteString)
exchange mode p sent = do
  let send frames = do
        let bytes = B.concat frames
        require (B.length bytes < 4096) "readiness batch exceeds atomic write limit"
        B.hPut (childInput p) bytes
      receive = B.hGetLine (childOutput p) >>= decodeReply
      version = "2025-11-25" :: Text
      initParams = object ["protocolVersion" .= version,"capabilities" .= object [],
                           "clientInfo" .= object ["name" .= String "worker","version" .= String "1"]]
      notify params = frame "notifications/initialized" (object params) Nothing
      ready = notify []
      listing i = frame "tools/list" (object []) (Just i)
      call step i = frame "tools/call" (object ["name" .= String "review",
                      "arguments" .= object ["step" .= String step]]) (Just i)
      early = call "early" 2
      late = call "late" 4
  send [frame "initialize" initParams (Just 1)]
  receive >>= flip field "result" >>= \r -> checkField r "protocolVersion" version
  send ([notify ["_meta" .= False] | mode `elem` [Delayed,NoRetry,Batch,Between]] ++ [listing 5])
  probe <- receive
  checkField probe "id" (5 :: Int)
  denied probe
  prior <- if mode == Delayed then send [early] >> fmap (:[]) receive else pure []
  send $ case mode of
    NoRetry -> [early,listing 3]
    Delayed -> [ready,listing 3,late]
    Valid -> [ready,early,listing 3,late]
    Between -> [early,listing 3,ready,late]
    _ -> [early,ready,listing 3,late]
  putMVar sent ()
  (out,err) <- communicate p B.empty
  replies <- mapM decodeReply (B.lines out)
  pure (prior ++ replies,err)

trial :: FilePath -> Int -> Mode -> String -> Int -> IO ()
trial host caps mode label sample = do
  sent <- newEmptyMVar
  exited <- newEmptyMVar
  let run = withChild 60000000 (proc host ["+RTS","-N" ++ show caps]) (\p -> exchange mode p sent)
      deadline = takeMVar sent >> timeout 5000000 (takeMVar exited) >>=
                   \done -> require (done == Just ()) "readiness host exceeded shutdown deadline"
  ((status,(answers,err)),()) <- concurrently (run <* putMVar exited ()) deadline
  require (status == ExitSuccess) (show (status,err))
  ids <- mapM (flip field "id") answers :: IO [Int]
  let expected = if mode == NoRetry then [2,3] else [2,3,4]
      reply i = maybe (fail ("missing reply " ++ show i)) pure (lookup i (zip ids answers))
  require (sort ids == expected) ("unexpected reply IDs " ++ show ids)
  first <- reply 2
  let applied = K.member "result" first
  if applied then checkFirst first "content" "text" "early" else denied first
  require (applied == (mode == Valid)) ("unexpected early admission in " ++ label)
  list <- reply 3
  if mode `elem` [NoRetry,Between] then denied list else checkFirst list "tools" "name" "review"
  unless (mode == NoRetry) (reply 4 >>= \r -> checkFirst r "content" "text" "late")
  effects <- decodeBytes err :: IO [Text]
  require (effects == ["early" | applied] ++ ["late" | mode /= NoRetry]) ("unexpected effects " ++ show effects)
  L.putStrLn (encode (object ["case" .= label,"capabilities" .= caps,"startingCode" .= (-32600 :: Int),
                              "earlyApplied" .= applied,"effects" .= effects,"replyOrder" .= ids,"sample" .= sample]))
  hFlush stdout

main :: IO ()
main = do
  args <- getArgs
  case args of
    [host,n] | [(caps,"")] <- reads n ->
      forM_ modes $ \(mode,label,count) -> forM_ [0..count-1] (trial host caps mode label)
    _ -> die "usage: hekate-readiness HOST CAPABILITIES"
