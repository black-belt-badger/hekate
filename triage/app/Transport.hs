module Transport (withQueue) where

import Control.Exception (IOException, bracket, bracketOnError, try)
import Control.Monad (void)
import Data.Aeson (FromJSON, eitherDecodeStrict', encode)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as L
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import qualified Data.Text as T
import qualified Data.Text.Encoding as UTF8
import Hekate
import qualified Hekate.Host as H
import System.Environment (lookupEnv)
import System.Exit (ExitCode(..))
import System.IO (hClose, hFlush)
import System.Process

-- Only a controlled loopback endpoint. The helper publishes a head and
-- waits for the entity request. Both phases share one process and one POST.
post :: String -> IORef (Maybe T.Text) -> Maybe Int -> H.Frame -> IO H.Incoming
post port pairing _ (H.Frame headers body) = do
  let child = (proc "python3" ["post.py",port]) {std_in=CreatePipe,std_out=CreatePipe}
      retire handles@(_,_,_,process) = cleanupProcess handles >> void (waitForProcess process)
  bracketOnError (createProcess child) retire $ \handles@(mi,mo,_,_) -> do
    input <- maybe (fail "missing helper input") pure mi
    output <- maybe (fail "missing helper output") pure mo
    let send value = L.hPutStrLn input value >> hFlush input
        readPart :: FromJSON a => IO a
        readPart = B.hGetLine output >>= either fail pure . eitherDecodeStrict'
        entity = do
          send "read"
          (kind,raw) <- readPart
          pure $ case kind :: T.Text of
            "ok" -> Right (UTF8.encodeUtf8 raw)
            "short" -> Left H.ShortBody
            "media" -> Left H.WrongMedia
            _ -> Left H.ReadFailure
    -- Only reuse the session the library has selected for an outgoing POST.
    writeIORef pairing (lookup "Mcp-Session-Id" headers)
    send (encode (headers, UTF8.decodeUtf8 body))
    (code,hs) <- readPart
    if code == 404 then writeIORef pairing Nothing else pure ()
    pure (H.Incoming code hs entity (retire handles))

-- A remote peer can decline retirement. Local disposal is independent.
dispose :: String -> IORef (Maybe T.Text) -> IO ()
dispose port pairing = do
  current <- readIORef pairing
  case current of
    Nothing -> pure ()
    Just sid -> void $ try @IOException $
      readProcess "python3" ["post.py",port,"delete"] (L.unpack (encode sid))

withQueue :: Revision -> Binding -> String -> (Connection -> IO a) -> IO (a,ExitCode)
withQueue rev Http port use = do
  pairing <- newIORef Nothing
  result <- H.httpConnection rev (post port pairing) (pure ()) (dispose port pairing) >>= use
  pure (result,ExitSuccess)
withQueue rev Stdio db use = do
  script <- maybe "peer.py" id <$> lookupEnv "TRIAGE_PEER"
  let date = if rev == July2026 then "2026-07-28" else "2025-11-25"
      child = (proc "python3" [script,"stdio",date,db]) {std_in=CreatePipe,std_out=CreatePipe}
  bracket (createProcess child) cleanupProcess $ \(inPipe,outPipe,_,process) -> do
    input <- maybe (fail "missing child input") pure inPipe
    output <- maybe (fail "missing child output") pure outPipe
    link <- H.stdio rev output input
    result <- use link
    hClose input
    status <- waitForProcess process
    pure (result,status)
