module TriagePeer (runPeer) where

import Control.Exception (bracket)
import Control.Monad (unless)
import Data.Aeson (eitherDecodeStrict')
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import qualified Data.CaseInsensitive as CI
import qualified Data.Text as T
import qualified Data.Text.Encoding as UTF8
import Network.HTTP.Types
import qualified Network.Socket as Socket
import qualified Network.Wai as Wai
import qualified Network.Wai.Handler.Warp as Warp
import PeerProtocol
import PeerStore
import System.IO

runPeer :: [String] -> IO ()
runPeer ["add",path,key,title] = addTicket path (T.pack key) (T.pack title)
runPeer [mode,date,path] | mode `elem` ["stdio","http"], T.pack date `elem` [nov,jul] =
  withStore path $ \db -> do
    let july = T.pack date == jul
    peer <- newPeer db july (mode=="http")
    if mode=="stdio" then serveStdio peer else serveHTTP peer july
runPeer _ = fail "usage: triage peer add DB TICKET TITLE | (stdio|http) DATE DB"

serveStdio :: Peer -> IO ()
serveStdio peer = do
  eof <- hIsEOF stdin
  unless eof $ do
    request <- B.hGetLine stdin >>= either fail pure . eitherDecodeStrict'
    (_,_,body) <- handle peer request []
    mapM_ (\v -> L.hPut stdout (encodeFrame v) >> B.hPutStrLn stdout "" >> hFlush stdout) body
    serveStdio peer

serveHTTP :: Peer -> Bool -> IO ()
serveHTTP peer july = bracket (Socket.socket Socket.AF_INET Socket.Stream Socket.defaultProtocol) Socket.close $ \socket -> do
  Socket.bind socket (Socket.SockAddrInet 0 (Socket.tupleToHostAddress (127,0,0,1)))
  Socket.listen socket 16
  port <- Socket.socketPort socket
  let ready = print port >> hFlush stdout
  Warp.runSettingsSocket (Warp.setBeforeMainLoop ready Warp.defaultSettings) socket (application peer july)

application :: Peer -> Bool -> Wai.Application
application peer july request respond =
  case Wai.requestMethod request of
    "GET" | atMcp -> disallowed
    "DELETE" | atMcp && july -> disallowed
             | atMcp -> case header headers "Mcp-Session-Id" of
                 Just sid | not (T.null sid) && noOrigin && header headers "MCP-Protocol-Version" == Just nov -> do
                   removed <- retire peer sid
                   empty (if removed then status204 else status404) []
                 _ -> bad
    "POST" | atMcp && noOrigin, Just raw <- header headers "Content-Length",
             not (T.null raw), T.all (\c -> c >= '0' && c <= '9') raw,
             Just (n,rest) <- B.readInteger (UTF8.encodeUtf8 raw), B.null rest, n > 0 && n <= 1048576,
             Wai.KnownLength declared <- Wai.requestBodyLength request, toInteger declared == n -> do
                body <- Wai.strictRequestBody request
                case eitherDecodeStrict' (L.toStrict body) of
                  Right value | L.length body == fromInteger n -> do
                    (status,extra,answer) <- handle peer value headers
                    let bytes = maybe L.empty encodeFrame answer
                        fields = [(CI.mk (UTF8.encodeUtf8 k),UTF8.encodeUtf8 v) | (k,v) <- extra]
                        media = [(hContentType,"application/json") | not (L.null bytes)]
                    respond (Wai.responseLBS (mkStatus status "") (fields ++ media ++ [(hContentLength,B.pack (show (L.length bytes)))]) bytes)
                  _ -> bad
           | otherwise -> bad
    _ -> empty status404 []
  where
    atMcp = Wai.rawPathInfo request == "/mcp" && B.null (Wai.rawQueryString request)
    headers = [(UTF8.decodeLatin1 (CI.original k),T.dropAround (\c -> c==' ' || c=='\t') (UTF8.decodeLatin1 v))
              | (k,v) <- Wai.requestHeaders request]
    noOrigin = not (any (\(k,v) -> T.toCaseFold k=="origin" && not (T.null v)) headers)
    empty status extra = respond (Wai.responseLBS status (extra ++ [(hContentLength,"0") | status /= status204]) L.empty)
    bad = empty status400 []
    disallowed = empty status405 [("Allow",if july then "POST" else "POST, DELETE")]
