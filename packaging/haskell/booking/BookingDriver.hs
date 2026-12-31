{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Monad (forM_, guard, when)
import Data.Aeson
import Data.Aeson.Types (Pair)
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as L
import Data.List (sort)
import Data.Text (Text)
import InstalledPeer
import System.Environment (getArgs)
import System.Exit (ExitCode(..), die)
import System.IO (hClose, hFlush, stdout)
import System.Process (proc)
import Verification.Process.Interactive

events :: [String]
events =
  [ "single", "repeat", "opaque", "other", "wrongReason", "wrongMeta", "subscription"
  , "truncated", "pending", "shutdown", "failure", "concurrent", "committed"
  ]

secondCancellation :: String -> Maybe [Pair]
secondCancellation event
  | event == "single" = Nothing
  | otherwise = Just $ case event of
      "opaque" -> ["_meta" .= object ["progressToken" .= False]]
      "other" -> ["requestId" .= String "other"]
      "wrongReason" -> ["reason" .= False]
      "wrongMeta" -> ["_meta" .= ([] :: [Value])]
      "subscription" -> ["_meta" .= object ["io.modelcontextprotocol/subscriptionId" .= False]]
      _ -> []

exchange :: String -> String -> Pipes -> IO () -> IO (B.ByteString,B.ByteString)
exchange rev event p startDeadline = do
  let send = B.hPut (childInput p)
      receive ident = do
        reply <- B.hGetLine (childOutput p) >>= decodeReply "booking"
        checkField reply "id" (ident :: Value)
        require (K.member "result" reply) ("missing booking result for " ++ show ident)
      marker expected = do
        line <- B.hGetLine (childError p)
        require (line == expected) ("expected booking marker " ++ show expected ++ ", got " ++ show line)
      request method params ident = frame method (object params) (ident :: Maybe Value)
      meta = ["_meta" .= object ["io.modelcontextprotocol/protocolVersion" .= String "2026-07-28",
                                  "io.modelcontextprotocol/clientCapabilities" .= object []] | rev == "jul"]
      call step ident = request "tools/call"
        (["name" .= String "review","arguments" .= object ["step" .= String step]] ++ meta) (Just ident)
      cancel fields = frame "notifications/cancelled"
        (Object (K.union (K.fromList fields) (K.fromList [("requestId",String "A"),("reason",String "stop")])))
        (Nothing :: Maybe Value)
      listing ident = request "tools/list" meta (Just ident)
      finish bytes = startDeadline >> communicate p bytes
  when (rev == "nov") $ do
    send (request "initialize"
      ["protocolVersion" .= String "2025-11-25","capabilities" .= object [],
       "clientInfo" .= object ["name" .= String "worker","version" .= String "1"]] (Just (Number 1)))
    receive (Number 1)
    send (request "notifications/initialized" [] Nothing)
  case event of
    "committed" -> do
      send (call "release" (String "A"))
      receive (String "A")
      send (cancel [] <> cancel [] <> listing (Number 2))
      receive (Number 2)
      finish B.empty
    _ -> do
      when (event == "concurrent") $ do
        send (call "other" (String "B"))
        marker "waiting"
      send (call "book" (String "A"))
      marker "booked"
      case event of
        "pending" -> send (cancel []) >> marker "releasing" >> finish B.empty
        "shutdown" -> do
          send "{"
          hClose (childInput p)
          marker "releasing"
          finish B.empty
        _ -> do
          send (cancel [] <> listing (Number 2))
          receive (Number 2)
          marker "releasing"
          if event == "truncated"
            then finish "{"
            else do
              send (maybe B.empty cancel (secondCancellation event) <> listing (Number 3))
              receive (Number 3)
              finish (if event == "failure" then B.empty else call "release" (Number 4))

parseCleanup :: B.ByteString -> Maybe (Bool, Bool, Integer)
parseCleanup diagnostic = do
  fields <- B.stripPrefix "(" (B.strip diagnostic) >>= B.stripSuffix ")"
  [normalField, heldField, countField] <- pure (B.split ',' fields)
  normal <- boolean normalField
  held <- boolean heldField
  (interrupted, rest) <- B.readInteger (B.strip countField)
  guard (B.null rest)
  pure (normal, held, interrupted)
  where
    boolean "True" = Just True
    boolean "False" = Just False
    boolean _ = Nothing

trial :: FilePath -> String -> String -> String -> IO ()
trial host caps rev event = do
  (status,(out,err)) <- withPeer "booking" 5000000 (proc host [rev,event,"+RTS","-N" ++ caps]) (exchange rev event)
  require (status == ExitSuccess) ("booking host failed " ++ show (rev,event,status,err))
  let abnormal = event `elem` ["truncated","shutdown","failure","pending"]
      silent = abnormal || event == "committed"
      expected = [(Number 4,"ready" :: Text)] ++ [(String "B","done") | event == "concurrent"]
  if silent
    then require (B.null out) ("unexpected booking output " ++ show out)
    else do
      replies <- mapM (decodeReply "booking") (B.lines out)
      ids <- mapM (flip field "id") replies
      require (sort ids == sort (map fst expected)) ("unexpected booking reply IDs " ++ show ids)
      forM_ expected $ \(ident,content) ->
        case lookup ident (zip ids replies) of
          Just reply -> checkFirst reply "content" "text" content
          Nothing -> fail ("missing booking reply for " ++ show ident)
  case parseCleanup err of
    Just (normal,held,interrupted) -> do
      require (normal == not abnormal && not held && interrupted == 0)
        ("unexpected booking cleanup " ++ show (rev,event,err))
      L.putStrLn (encode (object ["profile" .= rev,"event" .= event,"normalExit" .= normal,
                                  "cleanupInterrupted" .= interrupted,"bookingHeld" .= held,
                                  "bookReplies" .= fromEnum (event == "committed")]))
      hFlush stdout
    Nothing -> fail ("invalid booking diagnostics " ++ show (rev,event,err))

main :: IO ()
main = getArgs >>= \args -> case args of
  [host,caps] -> forM_ ["nov","jul"] $ \rev -> mapM_ (trial host caps rev) events
  _ -> die "usage: hekate-booking HOST CAPABILITIES"
