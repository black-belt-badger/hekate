module Transport (withQueue) where

import Control.Exception (IOException, bracket, bracketOnError, try)
import Control.Monad (void)
import Data.Aeson (FromJSON, eitherDecodeStrict', encode)
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy.Char8 as L
import qualified Data.Text as T
import qualified Data.Text.Encoding as UTF8
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import System.Environment (getExecutablePath, lookupEnv)
import System.Exit (ExitCode(..))
import System.IO (hClose, hFlush)
import System.Process

-- Only a controlled loopback endpoint. The helper publishes a head and
-- waits for the entity request. Both phases share one process and one POST.
post :: String -> Maybe Int -> Frame -> IO Incoming
post port _ (Frame headers body) = do
  self <- getExecutablePath
  let child = (proc self ["post",port]) {std_in=CreatePipe,std_out=CreatePipe}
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
            "short" -> Left ShortBody
            "media" -> Left WrongMedia
            _ -> Left ReadFailure
    send (encode (headers, UTF8.decodeUtf8 body))
    (code,hs) <- readPart
    pure (Incoming code hs entity (retire handles))

-- A remote peer can decline retirement. Local disposal is independent.
dispose :: String -> Maybe T.Text -> IO ()
dispose port current =
  case current of
    Nothing -> pure ()
    Just sid -> void $ try @IOException $ do
      self <- getExecutablePath
      readProcess self ["post",port,"delete"] (L.unpack (encode sid))

withQueue :: Revision -> Binding -> String -> (Connection -> IO a) -> IO (a,ExitCode)
withQueue rev Http port use = do
  result <- httpSessionConnection rev (post port) (pure ()) (dispose port) >>= use
  pure (result,ExitSuccess)
withQueue rev Stdio db use = do
  self <- getExecutablePath
  override <- lookupEnv "TRIAGE_PEER"
  let date = if rev == July2026 then "2026-07-28" else "2025-11-25"
      command = case override of
        Nothing -> proc self ["peer","stdio",date,db]
        Just script -> proc "python3" [script,"stdio",date,db]
      child = command {std_in=CreatePipe,std_out=CreatePipe}
  bracket (createProcess child) cleanupProcess $ \(inPipe,outPipe,_,process) -> do
    input <- maybe (fail "missing child input") pure inPipe
    output <- maybe (fail "missing child output") pure outPipe
    link <- stdio rev output input
    result <- use link
    hClose input
    status <- waitForProcess process
    pure (result,status)
