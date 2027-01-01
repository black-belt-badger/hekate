{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Monad (forM_, when)
import Data.Aeson
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as L
import Data.List (isPrefixOf)
import InstalledPeer
import System.Environment (getArgs)
import System.Exit (ExitCode(..), die)
import System.IO (hFlush, stdout)
import System.Process (proc)
import Verification.Process.Interactive (Pipes, childInput, childOutput, childError, communicate)

exchange :: String -> String -> Pipes -> IO () -> IO (B.ByteString, B.ByteString)
exchange profile scenario pipes startDeadline = do
  let send method params ident =
        B.hPut (childInput pipes) (frame method (object params) (ident :: Maybe Value))
      meta = ["_meta" .= object ["io.modelcontextprotocol/protocolVersion" .= String "2026-07-28",
                                 "io.modelcontextprotocol/clientCapabilities" .= object []] | profile == "jul"]
  when (profile == "nov") $ do
    send "initialize" ["protocolVersion" .= String "2025-11-25", "capabilities" .= object [],
                       "clientInfo" .= object ["name" .= String "tester", "version" .= String "1"]] (Just (Number 1))
    hello <- B.hGetLine (childOutput pipes) >>= decodeReply "owner initialize"
    checkField hello "id" (Number 1)
    require (K.member "result" hello) "missing owner initialize result"
    send "notifications/initialized" [] Nothing
  send "tools/call" (["name" .= String "reservation", "arguments" .= object ["step" .= String "reserve"]] ++ meta)
       (Just (String "A"))
  marker <- B.hGetLine (childError pipes)
  require (marker == "booked") "missing owner booked marker"
  startDeadline
  let tailBytes
        | "truncated" `isPrefixOf` scenario = "{"
        | scenario == "noticeThenInterrupt" =
            frame "notifications/cancelled" (object ["requestId" .= String "A"]) (Nothing :: Maybe Value)
        | otherwise = B.empty
  communicate pipes tailBytes

trial :: FilePath -> Int -> String -> String -> IO ()
trial host cap profile scenario = do
  (status, (reply, diag)) <- withPeer "owner" 5000000 (proc host [profile, scenario, "+RTS", "-N" ++ show cap])
                             (exchange profile scenario)
  require (status == ExitSuccess && B.null reply) ("unexpected owner exit or reply: " ++ show (status, reply))
  let killed = scenario /= "truncated"
      fields = B.split ',' (B.dropWhile (`elem` ("()" :: String)) (B.dropWhileEnd (`elem` ("()" :: String)) (B.strip diag)))
  require (fields == [B.pack (show killed), "True", "False"]) ("unexpected owner cleanup: " ++ show diag)
  L.putStrLn (encode (object ["profile" .= profile, "cap" .= cap, "scenario" .= scenario, "killed" .= killed,
                              "poolOpenAtReturn" .= True, "reservationHeld" .= False, "replies" .= (0 :: Int)]))
  hFlush stdout

main :: IO ()
main = do
  args <- getArgs
  case args of
    [host] -> forM_ [1,4] $ \cap -> forM_ ["nov","jul"] $ \profile ->
      forM_ ["single","double","truncated","truncatedThenInterrupt","noticeThenInterrupt","distinct",
             "truncatedTwice","truncatedFail"] (trial host cap profile)
    _ -> die "usage: hekate-owner-scope HOST"
