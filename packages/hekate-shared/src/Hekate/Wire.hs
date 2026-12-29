{-# LANGUAGE OverloadedStrings #-}
module Hekate.Wire where

import System.Timeout (Timeout)
import Control.Exception (SomeAsyncException, SomeException, fromException, throwIO, try)
import Data.Aeson (Value(..), FromJSON, Result(..), encode, fromJSON, object, (.=))
import qualified Data.Aeson.Key as K
import qualified Data.Aeson.KeyMap as KM
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.Text (Text)
import Data.Char (isAscii,isAlphaNum,isAlpha)
import Data.Scientific (toBoundedInteger)
import qualified Data.Text as T
import Hekate.Contract (Revision(..))

data Binding = Stdio | Http deriving (Eq,Show)
type Headers = [(Text,Text)]
data Frame = Frame Headers B.ByteString deriving (Eq,Show)
data Response = Response Int Headers B.ByteString deriving (Eq,Show)
type Exchange = Frame -> IO Response

date :: Revision -> Text
date July2026 = "2026-07-28"
date November2025 = "2025-11-25"

field :: Text -> Value -> Maybe Value
field k (Object o) = KM.lookup (K.fromText k) o
field _ _ = Nothing

validId :: Value -> Bool
validId (String _) = True
validId (Number n) = (toBoundedInteger n :: Maybe Int) /= Nothing
validId _ = False

cleanRequest :: Value -> Bool
cleanRequest v = field "result" v == Nothing && field "error" v == Nothing

get :: FromJSON a => Text -> Value -> Maybe a
get k v = case fromJSON <$> field k v of
  Just (Success a) -> Just a
  _ -> Nothing

insert :: Text -> Value -> Value -> Value
insert k v (Object o) = Object (KM.insert (K.fromText k) v o)
insert _ _ x = x

bytes :: Value -> B.ByteString
bytes = L.toStrict . encode

header :: Text -> Headers -> Maybe Text
header k hs = case [v | (n,v) <- hs,T.toLower n == T.toLower k] of
  [v] -> Just v
  _ -> Nothing

identity :: Value
identity = object ["name" .= String "bbb-prototype","version" .= String "13"]

addMeta :: Revision -> Value -> Value
addMeta November2025 p = p
addMeta July2026 p = insert "_meta" (object $
  ["io.modelcontextprotocol/protocolVersion" .= date July2026,
   "io.modelcontextprotocol/clientCapabilities" .= object [],
   "io.modelcontextprotocol/clientInfo" .= identity] ++ privateFields) p
  where privateFields = case field "_meta" p of
          Just (Object extras) -> [(k,v) | (k,v) <- KM.toList extras, applicationKey (K.toText k)]
          _ -> []

newtype VendorKey = VendorKey Text deriving (Eq,Show)
vendorKey :: Text -> Either Text VendorKey
vendorKey key | applicationKey key = Right (VendorKey key)
              | otherwise = Left "invalid or reserved application metadata key"

applicationKey :: Text -> Bool
applicationKey key = case T.splitOn "/" key of
  [prefix,label] -> case T.splitOn "." prefix of
    labels@(_:second:_) -> all validLabel labels && T.toLower second `notElem` ["modelcontextprotocol","mcp"] &&
                          bounded isAlphaNum validName label
    _ -> False
  _ -> False
  where
    bounded start inner t = not (T.null t) && start (T.head t) && isAlphaNum (T.last t) &&
                              T.all (\c -> isAscii c && inner c) t
    validLabel = bounded isAlpha (\c -> isAlphaNum c || c=='-')
    validName c = isAlphaNum c || c `elem` ("-_."::String)

meta :: Text -> Value -> Maybe Value
meta key params = field "_meta" params >>= field ("io.modelcontextprotocol/" <> key)

rpc :: Maybe Int -> Text -> Value -> Value
rpc ident method params = object (["jsonrpc" .= String "2.0","method" .= method,
    "params" .= params] ++ maybe [] (\i -> ["id" .= i]) ident)

-- The supervisor exclusively uses exception types in SomeAsyncException.
-- Arbitrary user exceptions sent by throwTo have no reliable delivery tag.
guardIO :: IO a -> IO (Either Text a)
guardIO action = do
  result <- try action
  case result of
    Right a -> pure (Right a)
    Left (e :: SomeException) -> case fromException e :: Maybe SomeAsyncException of
      Just _ -> throwIO e
      Nothing -> case fromException e :: Maybe Timeout of
        Just _ -> throwIO e
        Nothing -> pure (Left "synchronous or unclassified exception")

maxFrame :: Int
maxFrame = 65536

-- Parameterless pings may carry the common object metadata.
validPing :: Value -> Bool
validPing v = field "jsonrpc" v == Just (String "2.0") &&
  field "method" v == Just (String "ping") && cleanRequest v &&
  maybe False validId (field "id" v) && case field "params" v of
    Nothing -> True
    Just params@(Object ps) -> all (== "_meta") (KM.keys ps) && validRequestMeta params
    _ -> False

pong :: Value -> Value
pong ident = object ["jsonrpc" .= String "2.0","id" .= ident,"result" .= object []]

-- An omitted request metadata object is allowed on November requests.
-- July additionally requires the dated fields checked below.
validRequestMeta :: Value -> Bool
validRequestMeta params = case field "_meta" params of
  Nothing -> True
  Just (Object m) -> maybe True validToken (KM.lookup "progressToken" m)
  _ -> False

validClientFields :: Value -> Bool
validClientFields params =
  let obj (Object _) = True
      obj _ = False
      opt k check value = maybe True check (field k value)
      logLevel (String level) = level `elem` ["debug","info","notice","warning","error","critical","alert","emergency"]
      logLevel _ = False
      settingsMap (Object entries) = all obj (KM.elems entries)
      settingsMap _ = False
      caps v = obj v && opt "sampling" (\x -> obj x && opt "context" obj x && opt "tools" obj x) v &&
               opt "elicitation" (\x -> obj x && opt "form" obj x && opt "url" obj x) v &&
               opt "extensions" settingsMap v && opt "experimental" settingsMap v && opt "roots" obj v
  in maybe False caps (meta "clientCapabilities" params) && maybe True logLevel (meta "logLevel" params)
     && validRequestMeta params

validToken :: Value -> Bool
validToken (String _) = True
validToken (Number _) = True
validToken _ = False

-- A cancellation is a notification. progressToken is typed on requests
-- only. July gives the optional notification subscription ID a type.
cancellation :: Revision -> Value -> Maybe Value
cancellation rev v = do
  if field "jsonrpc" v == Just (String "2.0") && field "method" v == Just (String "notifications/cancelled")
     && field "id" v == Nothing then pure () else Nothing
  Object p <- field "params" v
  i <- KM.lookup "requestId" p
  let reason = case KM.lookup "reason" p of
        Nothing -> True
        Just (String _) -> True
        _ -> False
      metadata = case KM.lookup "_meta" p of
        Nothing -> True
        Just (Object m) -> case rev of
          November2025 -> True
          July2026 -> maybe True validId (KM.lookup "io.modelcontextprotocol/subscriptionId" m)
        _ -> False
  if validId i && reason && metadata && cleanRequest v then Just i else Nothing
