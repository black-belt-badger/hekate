{-# LANGUAGE OverloadedStrings #-}
module Hekate.Server (buildDisplay, Service, Intake(..), receiveCall, VendorKey, vendorKey, Decision(..), prepare, prepareCheckedService, exchange, onValidated, expireSession) where

import Control.Concurrent.MVar
import Control.DeepSeq (NFData,force)
import Control.Exception (evaluate)
import Data.Aeson (Value(..),eitherDecodeStrict', object, (.=))
import qualified Data.ByteString as B
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8)
import Hekate.Contract
import Hekate.Mirrors (compilePlan, matches, decodeHeader)
import Hekate.Wire

-- One operation per prepared service for this slice.
data Decision o = Return o | Refuse Text | AskAgain Text
data Phase = Cold | Starting Text | Active Text deriving Eq
-- Intake is private to the stdio driver. Only a worker may evaluate a
-- handler. A denial has its own correlated reply and needs no job slot.
data Intake = Denied (IO Response) | Pending (IO () -> IO Response)
data Service = Service (IO () -> Exchange) (IO ()) (Frame -> IO Intake)

receiveCall :: Service -> Frame -> IO Intake
receiveCall (Service _ _ receive) = receive

exchange :: Service -> Exchange
exchange svc = onValidated svc (pure ())

onValidated :: Service -> IO () -> Exchange
onValidated (Service run _ _) = run
expireSession :: Service -> IO ()
expireSession (Service _ expire _) = expire

prepare :: NFData i => Revision -> Binding -> Int -> Tool i o -> Maybe (Text,Text)
        -> (Maybe Text -> i -> IO (Decision o)) -> IO (Either Text Service)
prepare = build Nothing

prepareCheckedService :: NFData i => VendorKey -> Value -> (Value -> i -> Bool) -> Binding -> Int -> Tool i o -> Maybe (Text,Text)
                 -> (Maybe Text -> i -> IO (Decision o)) -> IO (Either Text Service)
prepareCheckedService (VendorKey k) declaration validate = build (Just (k,declaration,validate)) July2026

build :: NFData i => Maybe (Text,Value,Value -> i -> Bool) -> Revision -> Binding -> Int -> Tool i o -> Maybe (Text,Text)
      -> (Maybe Text -> i -> IO (Decision o)) -> IO (Either Text Service)
build extension rev binding ttl spec =
  assemble extension rev binding ttl (name spec) (description spec) (input spec) (Just (schema (output spec)))
    (Left . pack (output spec))

buildDisplay :: NFData i => Maybe (Text,Value,Value -> i -> Bool) -> Revision -> Binding -> Int -> Text -> Text -> Record i -> Maybe (Text,Text)
             -> (Maybe Text -> i -> IO (Decision [Text])) -> IO (Either Text Service)
buildDisplay extension rev binding ttl key desc inputs =
  assemble extension rev binding ttl key desc inputs Nothing Right

assemble :: NFData i => Maybe (Text,Value,Value -> i -> Bool) -> Revision -> Binding -> Int -> Text -> Text -> Record i ->
            Maybe Value -> (o -> Either Value [Text]) -> Maybe (Text,Text) ->
            (Maybe Text -> i -> IO (Decision o)) -> IO (Either Text Service)
assemble extension rev binding ttl key desc inputs outputSchema render mirror handler = fmap (>>= id) $ guardIO $ do
  let base = schema inputs
      apply (k,h) = do
        ps <- field "properties" base
        prop <- field k ps
        pure (insert "properties" (insert k (insert "x-mcp-header" (String h) prop) ps) base)
      annotated = case (rev,binding,mirror) of
        (July2026,Http,Just m) -> apply m
        _ -> Just base
  case annotated of
    Nothing -> pure (Left "unknown mirror field")
    Just inputSchema -> case compilePlan inputSchema of
      Left err -> pure (Left err)
      Right plan -> do
        let definition = object $ ["name" .= key,"description" .= desc,
                                 "inputSchema" .= inputSchema] ++ ["outputSchema" .= out | Just out <- [outputSchema]] ++
                         ["_meta" .= insert k value (object []) | Just (k,value,_) <- [extension]]
        size <- evaluate (B.length (bytes definition))
        if maybe False (\(k,_,_) -> not (applicationKey k)) extension then pure (Left "invalid application key")
        else if ttl < 0 || size > maxFrame - 1024 then pure (Left "invalid publication bounds") else do
          session <- newMVar (0::Int,Cold)
          let expire = modifyMVar_ session (\(n,_) -> pure (n,Cold))
              accept intake failed validated hs request = do
                let method = get "method" request :: Maybe Text
                    rawId = field "id" request
                    ident = case rawId of
                      Just i | validId i -> i
                      _ -> Null
                    isObject (Object _) = True
                    isObject _ = False
                    isText (String _) = True
                    isText _ = False
                    textAt k v = maybe False isText (field k v)
                    validHello = textAt "protocolVersion" p && maybe False isObject (field "capabilities" p) &&
                      maybe False (\i -> textAt "name" i && textAt "version" i) (field "clientInfo" p)
                    silent = pure (Response 202 [] B.empty)
                    p = maybe (object []) id (field "params" request)
                    modern = rev == July2026
                    http = binding == Http
                    response status extra branch = do
                      let raw = bytes (object (["jsonrpc" .= String "2.0"] ++ ["id" .= ident | ident /= Null] ++ branch))
                      _ <- evaluate (B.length raw)
                      pure (Response status extra raw)
                    fault status code msg = response status [] ["error" .= object
                      ["code" .= (code :: Int),"message" .= (msg :: Text)]]
                    malformed = fault 400 (-32602) "Invalid params"
                    mismatch = fault 400 (-32020) "Header mismatch"
                    ok extra pairs = response 200 extra ["result" .= object
                      (pairs ++ if modern then ["resultType" .= String "complete",
                       "_meta" .= object ["io.modelcontextprotocol/serverInfo" .= identity]] else [])]
                    cached = if modern then ["ttlMs" .= ttl,"cacheScope" .= String "private"] else []
                    cap = object ["tools" .= object []]
                    block t = object ["type" .= String "text","text" .= (t :: Text)]
                    refused why = ok [] ["isError" .= True,"content" .= [block why]]
                    validInfo = case meta "clientInfo" p of
                      Nothing -> True
                      Just info -> textAt "name" info && textAt "version" info
                    requestToken = if modern then get "requestState" p else Nothing
                    checked i = case extension of
                      Nothing -> True
                      Just (k,_,validate) -> maybe False (\v -> validate v i) (field "_meta" p >>= field k)
                    issue = do
                      let args = maybe (object []) id (field "arguments" p)
                          matched = matches plan args hs
                      if not modern && field "task" p /= Nothing
                        then fault 200 (-32601) "Task execution unavailable"
                        else if not (isObject args && textAt "name" p &&
                              field "inputResponses" p == Nothing &&
                              (if modern then maybe True isText (field "requestState" p)
                               else field "requestState" p == Nothing))
                        then malformed
                        else if get "name" p /= Just key then malformed
                        else if modern && http && not matched then mismatch
                        else case unpack Closed inputs args of
                          Left e -> refused e
                          Right i | not (checked i) -> malformed
                          Right i -> do
                            strict <- evaluate (force i)
                            () <- validated >>= evaluate
                            answer <- handler requestToken strict
                            case answer of
                              Return o -> case render o of
                                Left v -> ok [] ["structuredContent" .= v,"content" .= [block (decodeUtf8 (bytes v))]]
                                Right ts -> ok [] ["content" .= map block ts]
                              Refuse why -> refused why
                              AskAgain state | modern -> response 200 [] ["result" .= object
                                ["resultType" .= String "input_required","requestState" .= state]]
                              AskAgain _ -> fault 500 (-32603) "interaction not enabled"
                    route = case method of
                      Just "tools/list" | field "cursor" p /= Nothing -> malformed
                      Just "tools/list" -> ok [] (["tools" .= [definition]] ++ cached)
                      Just "tools/call" -> issue
                      Just "server/discover" | modern -> ok [] (["supportedVersions" .= [date rev],
                        "capabilities" .= cap] ++ cached)
                      Just "ping" | not modern -> ok [] []
                      _ -> fault (if modern then 404 else 200) (-32601) "Method not found"
                    validCaps = validClientFields p
                    sid = header "Mcp-Session-Id" hs
                    validInitialVersion = case [v | (k,v) <- hs, T.toLower k == "mcp-protocol-version"] of
                      [] -> True
                      [v] -> v == date rev
                      _ -> False
                    sessionMatches token = not http || sid == Just token
                    pairingStatus :: Phase -> Int
                    pairingStatus (Starting t) | sessionMatches t = 409
                    pairingStatus (Active t) | sessionMatches t = 202
                    pairingStatus _ | http && sid /= Nothing = 404
                                    | otherwise = 400
                    legacy = do
                      (_,phase) <- readMVar session
                      case (method,phase) of
                        -- Never promote a frame received before readiness.
                        -- An active call is tied to that exact pairing, even
                        -- if a new handshake completed before the worker ran.
                        (Just "tools/call",_) | Just Cold <- intake -> malformed
                        (Just "tools/call",_) | Just original <- intake,
                          original /= phase -> fault 409 (-32600) "Not ready"
                        (Just "initialize",_) | not validHello || (http && not validInitialVersion) -> malformed
                        (Just "initialize",_) | sid == Nothing -> do
                          modifyMVar session $ \cur@(n,phaseNow) -> case phaseNow of
                            Cold -> do
                              let token = "prototype-" <> T.pack (show (n+1))
                              success@(Response _ _ body) <- ok [("Mcp-Session-Id",token) | http]
                                ["protocolVersion" .= date rev,"capabilities" .= cap,"serverInfo" .= identity,
                                 "instructions" .= String "Use the declared tool schema"]
                              if B.length body <= maxFrame then pure ((n+1,Starting token),success)
                              else (cur,) <$> fault 500 (-32603) "Internal error"
                            _ -> (cur,) <$> fault 409 (-32600) "Service already in use"
                        _ | http && header "MCP-Protocol-Version" hs /= Just (date rev) -> malformed
                        (Just "ping",_) | not (validPing request) -> malformed
                        (Just "ping",Starting t) | sessionMatches t -> route
                        (Just "notifications/initialized",Starting t) | sessionMatches t -> do
                          accepted <- modifyMVar session $ \cur@(n,current) ->
                            pure (if current == Starting t then ((n,Active t),True) else (cur,False))
                          pure (Response (if accepted then 202 else 404) [] B.empty)
                        (Just "notifications/initialized",Active t) | sessionMatches t -> pure (Response 409 [] B.empty)
                        _ -> case pairingStatus phase of
                          409 -> fault 409 (-32600) "Not ready"
                          202 -> route
                          404 -> pure (Response 404 [] B.empty)
                          _ -> malformed
                    named = case method of
                      Just "resources/read" -> Just "uri"
                      Just "prompts/get" -> Just "name"
                      Just "tools/call" -> Just "name"
                      _ -> Nothing
                    -- Equality alone cannot validate a mirrored field. Check
                    -- literal text before comparing or decoding the sentinel.
                    standard k = case header k hs of
                      Just s | T.all (\c -> c >= ' ' && c <= '~') s -> Just s
                      _ -> Nothing
                    wrongName k = case (standard "Mcp-Name" >>= decodeHeader,get k p) of
                      (Just actual,Just expected) -> actual /= expected
                      _ -> True
                    rejectNotification = pure (Response 400 [] B.empty)
                    notification
                      | not (cleanRequest request && isObject p) = rejectNotification
                      | http && header "MCP-Protocol-Version" hs /= Just (date rev) = rejectNotification
                      | modern && http && (standard "Mcp-Method" /= method ||
                          meta "protocolVersion" p /= Just (String (date rev))) = rejectNotification
                      | modern = silent
                      | method == Just "notifications/initialized" &&
                          not (maybe True isObject (field "_meta" p)) = rejectNotification
                      | method /= Just "notifications/initialized" = do
                          (_,pairing) <- readMVar session
                          pure (Response (pairingStatus pairing) [] B.empty)
                      | otherwise = do
                          Response status _ _ <- legacy
                          pure (Response status [] B.empty)
                    process
                      | field "jsonrpc" request /= Just (String "2.0") || method == Nothing =
                          fault 400 (-32600) "Invalid request"
                      | rawId == Nothing =
                          notification
                      | ident == Null || not (cleanRequest request) ||
                        maybe False (T.isPrefixOf "notifications/") method = fault 400 (-32600) "Invalid request"
                      | not (isObject p) || (not modern && not (validRequestMeta p)) = malformed
                      | not modern = legacy
                      | not validInfo || not validCaps || not (maybe False isText (meta "protocolVersion" p)) = malformed
                      | http && (standard "Mcp-Method" /= method ||
                          fmap String (standard "MCP-Protocol-Version") /= meta "protocolVersion" p) = mismatch
                      | meta "protocolVersion" p /= Just (String (date rev)) =
                          response 400 [] ["error" .= object ["code" .= (-32022::Int),
                            "message" .= String "Unsupported version","data" .= object
                            ["supported" .= [date rev],"requested" .= meta "protocolVersion" p]]]
                      | http && maybe False wrongName named = mismatch
                      | otherwise = route
                -- Measure the actual escaped ID with a correlated fallback
                -- before any handler or session transition can take place.
                fallback@(Response _ _ err) <- fault 500 (-32603) "Internal error"
                if B.length err > maxFrame
                  then if http then pure (Response 413 [] B.empty) else fail "unrepresentable correlation ID"
                  else do
                    reply <- guardIO process
                    -- Preserve the normal correlated fallback. A cancelled
                    -- stdio worker must still report a failed release locally.
                    case reply of
                      Left _ -> failed
                      Right _ -> pure ()
                    case reply of
                      Right r@(Response _ _ b) | B.length b <= maxFrame -> pure r
                      _ | rawId == Nothing -> pure (Response 500 [] B.empty)
                        | otherwise -> pure fallback
              serve intake failed validated (Frame hs raw)
                | B.length raw > maxFrame = pure (Response 413 [] B.empty)
                | otherwise = case eitherDecodeStrict' raw of
                    Left _ -> pure (Response 400 [] (bytes (object ["jsonrpc" .= String "2.0",
                      "error" .= object ["code" .= (-32700::Int),"message" .= String "Parse error"]])))
                    Right v -> accept intake failed validated hs v
              receive frame
                | rev == July2026 = pure (Pending (\failed -> serve Nothing failed (pure ()) frame))
                | otherwise = do
                    (_,phase) <- readMVar session
                    let respond failed = serve (Just phase) failed (pure ()) frame
                    pure $ case phase of
                      Active _ -> Pending respond
                      _ -> Denied (respond (pure ()))
          pure (Right (Service (serve Nothing (pure ())) expire receive))
