{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Monad (forM_, unless)
import Data.Aeson
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as L
import InstalledPeer
import Data.List (sort)
import Data.Text (Text)
import System.Environment (getArgs)
import System.Exit (ExitCode(..), die)
import System.IO (hFlush, stdout)
import System.Process (proc)
import Verification.Process.Interactive

data Mode = NoRetry | Delayed | Valid | Batch | NoBad | Between deriving (Eq)
modes :: [(Mode, String, Int)]
modes = [(NoRetry,"noRetry",2),(Delayed,"delayed",2),(Valid,"valid",2),
         (Batch,"batch",8),(NoBad,"noBad",8),(Between,"between",8)]

request :: Text -> Value -> Maybe Int -> B.ByteString
request = frame

denied :: Object -> IO ()
denied reply = field reply "error" >>= \e -> checkField e "code" (-32600 :: Int)

exchange :: Mode -> Pipes -> IO () -> IO ([Object], B.ByteString)
exchange mode p sent = do
  let send frames = do
        let bytes = B.concat frames
        require (B.length bytes < 4096) "readiness batch exceeds atomic write limit"
        B.hPut (childInput p) bytes
      receive = B.hGetLine (childOutput p) >>= decodeReply "readiness"
      version = "2025-11-25" :: Text
      initParams = object ["protocolVersion" .= version,"capabilities" .= object [],
                           "clientInfo" .= object ["name" .= String "worker","version" .= String "1"]]
      notify params = request "notifications/initialized" (object params) Nothing
      ready = notify []
      listing i = request "tools/list" (object []) (Just i)
      call step i = request "tools/call" (object ["name" .= String "review",
                      "arguments" .= object ["step" .= String step]]) (Just i)
      early = call "early" 2
      late = call "late" 4
  send [request "initialize" initParams (Just 1)]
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
  sent
  (out,err) <- communicate p B.empty
  replies <- mapM (decodeReply "readiness") (B.lines out)
  pure (prior ++ replies,err)

trial :: FilePath -> Int -> Mode -> String -> Int -> IO ()
trial host caps mode label sample = do
  (status,(answers,err)) <- withPeer "readiness" 5000000 (proc host ["+RTS","-N" ++ show caps]) (exchange mode)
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
