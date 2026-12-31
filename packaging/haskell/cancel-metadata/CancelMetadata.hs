{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Monad (forM_, unless)
import Data.Aeson
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as L
import Data.List (sort)
import Data.Text (Text)
import InstalledPeer
import System.Environment (getArgs)
import System.Exit (ExitCode(..), die)
import System.IO (hFlush, stdout)
import System.Process (proc)
import Verification.Process.Interactive

data Profile = November | July deriving (Eq)
data Admission = Both | Neither | NovemberOnly deriving (Eq)
data Variant = Variant Text Object Admission

variants :: [Variant]
variants =
  [ Variant "omitted" K.empty Both
  , variant "empty" "_meta" (object []) Both
  , metadata "extension" "org.demo/x" (Bool False) Both
  , token "string" (String "p"), token "number" (Number (-0.5))
  , token "tokenFalse" (Bool False), token "tokenList" emptyList
  , token "tokenNull" Null, token "tokenObject" (object [])
  , variant "badMeta" "_meta" (Bool False) Neither
  , variant "badReason" "reason" emptyList Neither
  , variant "other" "requestId" (String "other") Neither
  , subscription "subscriptionText" (String "stream") Both
  , subscription "subscriptionNumber" (Number 17) Both
  , subscription "badSubscriptionBool" (Bool False) NovemberOnly
  , subscription "badSubscriptionList" emptyList NovemberOnly
  , subscription "badSubscriptionNull" Null NovemberOnly
  , subscription "badSubscriptionObject" (object []) NovemberOnly
  ]
  where
    emptyList = toJSON ([] :: [Value])
    variant name key value = Variant name (K.singleton key value)
    metadata name key value = variant name "_meta" (object [key .= value])
    token name value = metadata name "progressToken" value Both
    subscription name = metadata name "io.modelcontextprotocol/subscriptionId"

profileName :: Profile -> String
profileName November = "nov"
profileName July = "jul"

-- Match the text-mode peer's universal newlines, preserving the final delimiter.
newlines :: B.ByteString -> B.ByteString
newlines bytes = B.pack (normalize (B.unpack bytes))
  where
    normalize ('\r':'\n':rest) = '\n' : normalize rest
    normalize ('\r':rest) = '\n' : normalize rest
    normalize (c:rest) = c : normalize rest
    normalize [] = []

exchange :: Profile -> Object -> Pipes -> IO () -> IO (B.ByteString,B.ByteString)
exchange profile fields p startDeadline = do
  let send method params ident = B.hPut (childInput p) (frame method params (ident :: Maybe Value))
      receive = B.hGetLine (childOutput p) >>= decodeReply "cancel metadata"
      version = "2025-11-25" :: Text
      meta = ["_meta" .= object ["io.modelcontextprotocol/protocolVersion" .= String "2026-07-28",
                                  "io.modelcontextprotocol/clientCapabilities" .= object []] | profile == July]
      call step ident = send "tools/call" (object (["name" .= String "review",
                          "arguments" .= object ["step" .= String step]] ++ meta)) (Just ident)
  unless (profile == July) $ do
    send "initialize" (object ["protocolVersion" .= version,"capabilities" .= object [],
          "clientInfo" .= object ["name" .= String "worker","version" .= String "1"]]) (Just (Number 1))
    receive >>= flip field "result" >>= \r -> checkField r "protocolVersion" version
    send "notifications/initialized" (object []) Nothing
  call "work" (String "active")
  waiting <- B.hGetLine (childError p)
  require (waiting == "waiting" || waiting == "waiting\r") ("unexpected waiting marker " ++ show waiting)
  let defaults = K.fromList [("requestId",String "active"),("reason",String "stop")]
  send "notifications/cancelled" (Object (K.union fields defaults)) Nothing
  send "tools/list" (object meta) (Just (Number 2))
  fence <- receive
  checkField fence "id" (2 :: Int)
  checkFirst fence "tools" "name" "review"
  call "release" (Number 3)
  startDeadline
  communicate p B.empty

trial :: FilePath -> String -> Profile -> Variant -> IO ()
trial host caps profile (Variant name fields admission) = do
  let rev = profileName profile
  (status,(out,err)) <- withPeer "cancel metadata" 4000000 (proc host [rev,"+RTS","-N" ++ caps]) (exchange profile fields)
  require (status == ExitSuccess) (show (status,err))
  interrupted <- case newlines err of
    "interrupted\neffects=0\n" -> pure True
    "effects=1\n" -> pure False
    _ -> fail ("unexpected cancellation diagnostics " ++ show err)
  replies <- mapM (decodeReply "cancel metadata") (B.lines (newlines out))
  ids <- mapM (flip field "id") replies :: IO [Value]
  let active = String "active"
      release = Number 3
      expected = admission == Both || (admission == NovemberOnly && profile == November)
  require (sort ids == sort (release : [active | not interrupted])) ("unexpected cancellation replies " ++ show ids)
  forM_ (zip ids replies) $ \(ident,r) ->
    checkFirst r "content" "text" (if ident == active then "applied" else "resumed")
  require (interrupted == expected) ("unexpected cancellation verdict " ++ show (rev,name,err))
  L.putStrLn (encode (object ["profile" .= rev,"variant" .= name,"params" .= fields,"expectedStop" .= expected,
                              "interrupted" .= interrupted,"activeReply" .= (if interrupted then Null else String "applied"),
                              "effect" .= fromEnum (not interrupted)]))
  hFlush stdout

main :: IO ()
main = getArgs >>= \args -> case args of
  [host,caps] -> forM_ [November,July] $ \profile -> mapM_ (trial host caps profile) variants
  _ -> die "usage: hekate-cancel-metadata HOST CAPABILITIES"
