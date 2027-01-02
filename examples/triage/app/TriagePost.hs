module TriagePost (runPost) where

import Control.Exception (IOException, catch)
import Data.Aeson (FromJSON, eitherDecodeStrict', encode)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as L
import qualified Data.CaseInsensitive as CI
import qualified Data.Text as T
import qualified Data.Text.Encoding as UTF8
import Network.HTTP.Client
import Network.HTTP.Types (hAccept, hAcceptEncoding, hContentType, statusCode)
import System.IO
import System.Timeout (timeout)
import Text.Read (readMaybe)

readValue :: FromJSON a => IO a
readValue = B.hGetLine stdin >>= either fail pure . eitherDecodeStrict'

runPost :: String -> Bool -> IO ()
runPost address deleting = do
  portNumber <- case readMaybe address of
    Just n | n > 0 && n <= 65535 -> pure n
    _ -> fail "invalid loopback port"
  let micros = if deleting then 250000 else 6000000
      req = defaultRequest { host="127.0.0.1", port=portNumber, path="/mcp",redirectCount=0,
                              requestHeaders=[(hAcceptEncoding,"identity")],
                              decompress=const False,checkResponse = \_ _ -> pure (),
                              responseTimeout=responseTimeoutMicro micros }
  manager <- newManager (managerSetProxy noProxy defaultManagerSettings)
  if deleting then do
    sid <- readValue
    let del = req {method="DELETE",requestHeaders=requestHeaders req ++ [("MCP-Protocol-Version","2025-11-25"),("Mcp-Session-Id",UTF8.encodeUtf8 sid)]}
    _ <- timeout micros (withResponse del manager (const (pure ())))
    pure ()
  else do
    (hs,raw) <- readValue
    let fields = [(CI.mk (UTF8.encodeUtf8 k),UTF8.encodeUtf8 v) | (k,v) <- hs]
        post = req {method="POST",requestBody=RequestBodyBS (UTF8.encodeUtf8 raw),
                    requestHeaders=requestHeaders req ++ fields ++ [(hContentType,"application/json"),(hAccept,"application/json, text/event-stream")]}
    withResponse post manager $ \response -> do
      let headers = [(UTF8.decodeLatin1 (CI.original k),T.dropAround (\c -> c==' ' || c=='\t') (UTF8.decodeLatin1 v)) | (k,v) <- responseHeaders response]
      L.putStrLn (encode (statusCode (responseStatus response),headers))
      hFlush stdout
      eof <- hIsEOF stdin
      if eof then pure () else do
        instruction <- B.hGetLine stdin
        if instruction /= "read" then pure () else do
          answer <- readEntity response `catch` httpFailure `catch` (\(_ :: IOException) -> pure lost)
          L.putStrLn (encode answer)
          hFlush stdout

lost :: (T.Text,T.Text)
lost = ("lost","")

httpFailure :: HttpException -> IO (T.Text,T.Text)
httpFailure (HttpExceptionRequest _ (ResponseBodyTooShort _ _)) = pure ("short","")
-- During the entity read, these errors mean the chunk framing ended before
-- the body could be completed. The response head was already published.
httpFailure (HttpExceptionRequest _ InvalidChunkHeaders) = pure ("short","")
httpFailure (HttpExceptionRequest _ IncompleteHeaders) = pure ("short","")
httpFailure _ = pure lost

readEntity :: Response BodyReader -> IO (T.Text,T.Text)
readEntity response = loop 0 []
  where
    loop total chunks = do
      next <- timeout 6000000 (brRead (responseBody response))
      case next of
        Just bytes | B.null bytes ->
          let body = B.concat (reverse chunks)
              media = T.toCaseFold . T.strip . T.takeWhile (/=';') . UTF8.decodeLatin1 <$> lookup hContentType (responseHeaders response)
          in pure $ if total > 0 && media /= Just "application/json" then ("media","")
                    else either (const lost) ("ok",) (UTF8.decodeUtf8' body)
                   | total+B.length bytes <= 1048576 -> loop (total+B.length bytes) (bytes:chunks)
        _ -> pure lost
