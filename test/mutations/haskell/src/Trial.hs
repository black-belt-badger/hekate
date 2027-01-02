{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}
module Trial (Trial(..), Outcome(..), runTrial, runLogged, replaceOnce) where

import Control.Concurrent.Async (concurrently_)
import Control.Exception (IOException, displayException, mask, onException, try)
import Control.Monad (unless, void)
import Data.Aeson (encode, object, (.=))
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import System.Directory (doesFileExist)
import System.Environment (getEnvironment)
import System.Exit (ExitCode(..))
import System.FilePath ((</>), takeFileName)
import System.IO (Handle, IOMode(WriteMode), hClose, hFlush, openBinaryFile)
import System.IO.Temp (withSystemTempDirectory)
import System.Process (CreateProcess(..), proc)
import Verification.Process.Interactive (ChildTimeout, childError, childInput, childOutput, withChild)

data Trial = Trial
  { caseId :: String
  , label :: String
  , command :: [String]
  , expected :: Maybe B.ByteString
  , deadline :: Int
  }

data Outcome
  = Passed | Detected | Survived | SetupFailure | MissingReceipt | EmptyReceipt
  | CompilerFailure | TimedOut | UnexpectedDiagnostic | Interrupted
  deriving (Eq, Show)

replaceOnce :: BS.ByteString -> BS.ByteString -> BS.ByteString -> Either String BS.ByteString
replaceOnce old new original
  | BS.null old || BS.null match || old `BS.isInfixOf` BS.drop 1 match =
      Left "edit requires exactly one match"
  | otherwise = Right (before <> new <> BS.drop (BS.length old) match)
  where
    (before, match) = BS.breakSubstring old original

-- The preparer puts trusted inputs in this case's private tree and returns
-- the working directory. Evidence is created outside that tree by the caller.
runTrial :: FilePath -> Trial -> (FilePath -> IO FilePath) -> IO Outcome
runTrial evidence trial prepare = do
  report Interrupted Nothing
  result <- try @IOException $ withSystemTempDirectory "hekate-mutation" $ \work -> do
    let proof = work </> "compiled"
        compiler = work </> "compiler.status"
        markerText = takeFileName work
        marker = B.pack ("\0" ++ markerText ++ "\0")
        stdoutPath = evidence </> "stdout"
        stderrPath = evidence </> "stderr"
    BS.writeFile stdoutPath BS.empty
    BS.writeFile stderrPath BS.empty
    let collect = do
          receipt <- optionalFile proof
          BS.writeFile (evidence </> "compiled") (maybe BS.empty id receipt)
          status <- optionalFile compiler
          BS.writeFile (evidence </> "compiler.status") (maybe BS.empty id status)
          raw <- BS.readFile stderrPath
          let (early, boundary) = BS.breakSubstring marker raw
              late = BS.drop (BS.length marker) boundary
          BS.writeFile stderrPath (early <> late)
          BS.writeFile (evidence </> "detector.stderr") late
          pure (receipt, status >>= fmap fst . B.readInt, not (BS.null boundary), late)
    case command trial of
      [] -> fail "empty trial command"
      executable : args -> do
        execution <- flip onException (void (try @IOException collect)) $ do
          tree <- prepare work
          inherited <- getEnvironment
          let overrides = [ ("BASH_ENV", tree </> "observe.bash")
                          , ("TMPDIR", work), ("HEKATE_COMPILED", proof)
                          , ("HEKATE_TRIAL_COMPILER", compiler)
                          , ("HEKATE_TRIAL_MARKER", markerText) ]
              environment = overrides ++ filter (\(key, _) -> lookup key overrides == Nothing) inherited
              process = (proc executable args) { cwd = Just tree, env = Just environment }
          try @ChildTimeout (runLogged evidence (deadline trial) process)
        (receipt, compilerCode, boundary, late) <- collect
        pure $ case execution of
          Left _ -> (TimedOut, Nothing)
          Right status ->
            (classify trial status receipt compilerCode boundary late, Just (exitNumber status))
  case result of
    Left err -> do
      writeFile (evidence </> "diagnostic") (displayException err ++ "\n")
      report SetupFailure Nothing
      pure SetupFailure
    Right (outcome, status) -> report outcome status >> pure outcome
  where
    report :: Outcome -> Maybe Int -> IO ()
    report outcome status = L.writeFile (evidence </> "result.json") $ encode $ object
      [ "case" .= caseId trial, "label" .= label trial, "command" .= command trial
      , "witness" .= fmap B.unpack (expected trial), "exit" .= status
      , "deadlineMicros" .= deadline trial, "result" .= show outcome ]

optionalFile :: FilePath -> IO (Maybe BS.ByteString)
optionalFile path = do
  present <- doesFileExist path
  if present then Just <$> BS.readFile path else pure Nothing

runLogged :: FilePath -> Int -> CreateProcess -> IO ExitCode
runLogged evidence micros process =
  withCapture (evidence </> "stdout") $ \out ->
    withCapture (evidence </> "stderr") $ \err ->
      fmap fst $ withChild micros process $ \pipes -> do
        hClose (childInput pipes)
        concurrently_ (capture (childOutput pipes) out) (capture (childError pipes) err)

-- Close the evidence only after the process owner joins its pipe readers.
-- Keep the original exception if a close also fails during unwinding.
withCapture :: FilePath -> (Handle -> IO a) -> IO a
withCapture path use = mask $ \restore -> do
  handle <- openBinaryFile path WriteMode
  value <- restore (use handle) `onException` void (try @IOException (hClose handle))
  hClose handle
  pure value

capture :: Handle -> Handle -> IO ()
capture from to = do
  chunk <- BS.hGetSome from 32768
  unless (BS.null chunk) (BS.hPut to chunk >> hFlush to >> capture from to)

exitNumber :: ExitCode -> Int
exitNumber ExitSuccess = 0
exitNumber (ExitFailure code) = code

classify :: Trial -> ExitCode -> Maybe BS.ByteString -> Maybe Int -> Bool -> BS.ByteString -> Outcome
classify trial status receipt compilerCode boundary err
  | Just code <- compilerCode, code `elem` [126, 127] = SetupFailure
  | Just code <- compilerCode, code /= 0 = CompilerFailure
  | exitNumber status == 124 = TimedOut
  | exitNumber status `elem` [125, 126, 127] = SetupFailure
  | Nothing <- compilerCode = SetupFailure
  | Nothing <- receipt = MissingReceipt
  | Just proof <- receipt, BS.null proof = EmptyReceipt
  | not boundary = SetupFailure
  | status == ExitSuccess = maybe Passed (const Survived) (expected trial)
  | status == ExitFailure 1
  , Just witness <- expected trial
  , witness `elem` B.lines err = Detected
  | otherwise = UnexpectedDiagnostic
