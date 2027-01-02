module PeerProtocol (Peer, newPeer, handle, retire, nov, jul, header) where

import Control.Concurrent.MVar
import Data.Aeson
import qualified Data.Aeson.KeyMap as K
import qualified Data.Aeson.Key as Key
import qualified Data.ByteString.Base64 as Base64
import Data.Int (Int64)
import Data.List (partition)
import Data.Maybe (fromMaybe)
import Data.Scientific (toBoundedInteger)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as UTF8
import qualified Database.SQLite3 as SQL
import PeerStore

nov, jul :: Text
nov = "2025-11-25"
jul = "2026-07-28"

pref :: Text -> Key
pref = Key.fromText . ("io.modelcontextprotocol/" <>)

type Headers = [(Text,Text)]
type Reply = (Int,Headers,Maybe Value)
type Sessions = [(Text,Bool)]
data Peer = Peer SQL.Database Bool Bool (MVar Sessions)

newPeer :: SQL.Database -> Bool -> Bool -> IO Peer
newPeer db july http = Peer db july http <$> newMVar []

header :: Headers -> Text -> Maybe Text
header hs name = case [v | (k,v) <- hs, T.toCaseFold k == T.toCaseFold name] of
  [v] | T.all (\c -> c >= ' ' && c <= '~') v -> Just v
  _ -> Nothing

decodeName :: Text -> Maybe Text
decodeName raw
  | Just rest <- T.stripPrefix "=?base64?" raw, T.isSuffixOf "?=" raw = do
      payload <- T.stripSuffix "?=" rest
      bytes <- either (const Nothing) Just (Base64.decode (UTF8.encodeUtf8 payload))
      either (const Nothing) Just (UTF8.decodeUtf8' bytes)
  | otherwise = Just raw

retire :: Peer -> Text -> IO Bool
retire (Peer _ _ _ sessions) sid = modifyMVar sessions $ \xs ->
  let (found,rest) = partition ((==sid) . fst) xs in pure (rest,not (null found))

asObject :: Value -> Maybe Object
asObject (Object o) = Just o
asObject _ = Nothing

text :: Value -> Maybe Text
text (String v) = Just v
text _ = Nothing

obj :: Object -> Key -> Maybe Object
obj o k = asObject (fromMaybe (object []) (K.lookup k o))

info :: Value
info = object ["name" .= String "local-queue","version" .= String "1"]

implementation :: Value -> Bool
implementation (Object o) = all (maybe False (const True) . (>>= text) . flip K.lookup o) ["name","version"]
implementation _ = False

capabilities :: Maybe Value -> Bool
capabilities (Just (Object o)) = all valid [("roots",[]),("sampling",["context","tools"]),("elicitation",["form","url"])] &&
  all (maybe False (all isObj) . obj o) ["extensions","experimental"]
  where valid (k,ks) = maybe False (\sub -> all (maybe False (const True) . obj sub) ks) (obj o k)
        isObj (Object _) = True
        isObj _ = False
capabilities _ = False

handle :: Peer -> Value -> Headers -> IO Reply
handle (Peer db july http sessions) (Object request) hs = modifyMVar sessions $ \xs -> do
  let ident = K.lookup "id" request
      notice = ident == Nothing
      usable (String _) = True
      usable (Number n) = case toBoundedInteger n :: Maybe Int64 of Just _ -> True; _ -> False
      usable _ = False
      base = ["jsonrpc" .= String "2.0"] ++ ["id" .= i | Just i <- [ident], usable i]
      err ys status code message detail = pure (ys, if notice then (if http then max 400 status else 202,[],Nothing)
                                     else (status,[],Just (object (base ++ ["error" .= object
                                      (["code" .= (code :: Int),"message" .= (message :: Text)] ++ detail)]))))
      bad status code msg = err xs status code msg []
      silent ys = pure (ys,(202,[],Nothing))
      success ys headers (Object value) = pure (ys,(200,headers,Just (object (base ++ ["result" .= Object dated]))))
        where dated | july = K.insert "_meta" (object [pref "serverInfo" .= info])
                             (K.union value (K.singleton "resultType" (String "complete")))
                    | otherwise = value
      success _ _ _ = fail "invalid queue response"
      cache = if july then ["ttlMs" .= Number 0,"cacheScope" .= String "private"] else []
      method = K.lookup "method" request >>= text
      call ys p meta
        | not july && K.member "task" p = err ys 200 (-32601) "Task execution unavailable" []
        | K.member "inputResponses" p = err ys 400 (-32602) "Only state-based continuations are supported" []
        | Just name <- K.lookup "name" p >>= text, Just args <- obj p "arguments" =
          if name `notElem` ["queue.get","queue.receipt","queue.claim"] then err ys 200 (-32602) "Unknown tool" []
          else if name=="queue.claim" && not (maybe False idFits ident) then err ys 400 (-32602) "Correlation ID exceeds assignment budget" []
          else if K.member "requestState" p && not (july && name=="queue.claim" && state /= Nothing) then err ys 200 (-32602) "Invalid state" []
          else if july && K.member policy meta && (name/="queue.claim" || K.lookup policy meta /= Just
                   (object ["operation" .= fromMaybe Null (K.lookup "reference" args)]))
               then err ys 200 (-32602) "Agreement does not match the operation" []
          else invoke db july name args state >>= success ys []
        | otherwise = err ys 400 (-32602) "Invalid tool call parameters" []
        where state = K.lookup "requestState" p >>= text
      dispatch ys m p meta
        | notice = silent ys
        | m=="initialize" && not july =
          if (K.lookup "protocolVersion" p >>= text) == Nothing || (K.lookup "capabilities" p >>= asObject) == Nothing ||
             not (maybe False implementation (K.lookup "clientInfo" p)) then bad 400 (-32602) "Invalid initialization parameters"
          else if http && any ((=="mcp-protocol-version") . T.toCaseFold . fst) hs && header hs "MCP-Protocol-Version" /= Just nov
               then bad 400 (-32602) "Wrong protocol version"
          else do
            sid <- if http then freshToken 18 else pure "stdio"
            let active = filter ((/=sid).fst) ys ++ [(sid,False)]
            success (drop (max 0 (length active-16)) active) [("Mcp-Session-Id",sid) | http]
              (object ["protocolVersion" .= nov,"serverInfo" .= info,"capabilities" .= object ["tools" .= object []]])
        | july && m=="server/discover" = success ys [] (object (["supportedVersions" .= [jul],"capabilities" .= object ["tools" .= object []]] ++ cache))
        | not july && m=="ping" = success ys [] (object [])
        | m=="tools/list" = case K.lookup "cursor" p of
            Just cursor | cursor /= String "actions" -> err ys 400 (-32602) "Invalid cursor" []
            cursor -> case catalog july (cursor/=Nothing) of
              Object o -> success ys [] (Object (K.union o (K.fromList cache)))
              _ -> fail "invalid queue catalog"
        | m=="tools/call" = call ys p meta
        | otherwise = err ys (if july then 404 else 200) (-32601) "Method not found" []
      route m p meta
        | july = case K.lookup (pref "protocolVersion") meta >>= text of
            Nothing -> bad 400 (-32602) "Invalid profile metadata"
            Just version
              | not notice && (not (capabilities (K.lookup (pref "clientCapabilities") meta)) ||
                  maybe False (not . implementation) (K.lookup (pref "clientInfo") meta)) -> bad 400 (-32602) "Invalid profile metadata"
              | http && (header hs "MCP-Protocol-Version" /= Just version || header hs "Mcp-Method" /= Just m) -> bad 400 (-32020) "Header mismatch"
              | version /= jul -> err xs 400 (-32022) "Unsupported protocol version" ["data" .= object ["requested" .= version,"supported" .= [jul]]]
              | http && m `elem` ["tools/call","prompts/get","resources/read"] &&
                   (source==Nothing || (header hs "Mcp-Name" >>= decodeName) /= source) -> bad 400 (-32020) "Header mismatch"
              | otherwise -> dispatch xs m p meta
        | m=="initialize" = dispatch xs m p meta
        | otherwise = case if http then header hs "Mcp-Session-Id" else Just "stdio" of
            Just sid | not (T.null sid) ->
              if http && header hs "MCP-Protocol-Version" /= Just nov then bad 400 (-32602) "Wrong protocol version"
              else case lookup sid xs of
                Nothing -> bad 404 (-32001) "Unknown session"
                Just ready -> let active = filter ((/=sid).fst) xs ++ [(sid, ready || m=="notifications/initialized")]
                              in if m=="notifications/initialized" then silent active
                                 else if not ready && m/="ping" then err active 200 (-32600) "Not initialized" []
                                 else dispatch active m p meta
            _ -> bad 400 (-32600) "Invalid session field"
          where source = K.lookup (if m=="resources/read" then "uri" else "name") p >>= text
  case (method, obj request "params") of
    (Just m,Just p)
      | K.lookup "jsonrpc" request /= Just (String "2.0") || any (`K.member` request) ["result","error"] || maybe False (not . usable) ident -> invalid bad
      | notice && not ("notifications/" `T.isPrefixOf` m) -> bad 200 (-32600) "Invalid notification"
      | not notice && "notifications/" `T.isPrefixOf` m -> bad 400 (-32600) "Unexpected notification id"
      | not notice && not (validMeta july (obj p "_meta")) -> bad 400 (-32602) "Invalid request metadata"
      | m=="notifications/initialized" && not july && obj p "_meta"==Nothing -> bad 400 (-32602) "Invalid notification metadata"
      | otherwise -> route m p (fromMaybe K.empty (obj p "_meta"))
    _ -> invalid bad
  where invalid bad = bad 400 (-32600) "Invalid Request"
handle _ _ _ = pure (400,[],Just (object ["jsonrpc" .= String "2.0","error" .= object ["code" .= Number (-32600),"message" .= String "Invalid Request"]]))

validMeta :: Bool -> Maybe Object -> Bool
validMeta july (Just meta) = maybe True token (K.lookup "progressToken" meta) &&
  (not july || maybe True (\v -> v `elem` map String ["debug","info","notice","warning","error","critical","alert","emergency"])
                          (K.lookup (pref "logLevel") meta))
  where token (String _) = True
        token (Number _) = True
        token _ = False
validMeta _ _ = False
