{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (AsyncCancelled(..), cancel, wait, waitCatch, withAsync)
import Control.Exception (fromException, onException)
import Control.Monad (forM_, unless, when)
import qualified Data.ByteString.Char8 as B
import Data.List (isPrefixOf)
import System.Directory (copyFile, createDirectory, doesDirectoryExist, doesFileExist, getFileSize)
import System.FilePath ((</>), takeDirectory, takeFileName)
import System.IO.Error (isDoesNotExistError, tryIOError)
import System.IO.Temp (withSystemTempDirectory)
import System.Timeout (timeout)
import Trial (Outcome(..), Trial(..), replaceOnce, runTrial)

main :: IO ()
main = withSystemTempDirectory "hekate-trial-tests" $ \suite -> do
  assert "one match" (replaceOnce "old" "new" "one old value" == Right "one new value")
  forM_ ["none", "old old", "ololo"] $ \input ->
    assert "reject absent or ambiguous edits" (either (const True) (const False)
      (replaceOnce (if input == "ololo" then "olo" else "old") "new" input))
  forM_ [("control", Passed), ("detected", Detected), ("survived", Survived),
         ("absent", MissingReceipt), ("empty", EmptyReceipt), ("compiler", CompilerFailure),
         ("unrelated", UnexpectedDiagnostic), ("stdout", UnexpectedDiagnostic),
         ("early", UnexpectedDiagnostic), ("prefix", UnexpectedDiagnostic),
         ("wrong-exit", UnexpectedDiagnostic), ("detector-timeout", TimedOut),
         ("launch", SetupFailure), ("setup", SetupFailure), ("preflight", SetupFailure)] $ \(mode, wanted) -> do
    result <- run suite mode 5000000
    assert (mode ++ " classified as " ++ show result) (result == wanted)
      `onException` dump (suite </> mode)
  early <- B.readFile (suite </> "early" </> "stderr")
  late <- B.readFile (suite </> "early" </> "detector.stderr")
  assert "preserve early witness without using it" (witness `elem` B.lines early && late == "unrelated\n")
  out <- B.readFile (suite </> "stdout" </> "stdout")
  assert "preserve stdout independently" (witness `elem` B.lines out)
  forM_ ["complete", "expire", "interrupt-1", "interrupt-2", "interrupt-3"] $ \mode -> do
    let budget = if mode == "expire" then 4000000 else 20000000
    flip onException (dump (suite </> mode)) $ withAsync (run suite mode budget) $ \worker -> do
      let ready = suite </> mode </> "ready"
      within "readiness" (eventually (doesFileExist ready))
      info <- lines <$> readFile ready
      case info of
        [tree, leader, child] -> do
          if "interrupt-" `isPrefixOf` mode
            then do
              let markerBytes = length (takeFileName (takeDirectory tree)) + 2
                  readyBytes = markerBytes + length ("child starting\n" :: String)
              within "captured stderr" $ eventually $
                (>= fromIntegral readyBytes) <$> getFileSize (suite </> mode </> "stderr")
              within "cancellation" (cancel worker)
              result <- waitCatch worker
              case result of
                Left err | Just AsyncCancelled <- fromException err -> pure ()
                _ -> fail ("expected async cancellation, got " ++ show result)
              body <- B.readFile (suite </> mode </> "result.json")
              assert "interrupted evidence retained" ("\"Interrupted\"" `B.isInfixOf` body)
            else do
              result <- within "child completion" (wait worker)
              assert ("cleanup result " ++ show result)
                (result == if mode == "complete" then Survived else TimedOut)
          gone <- not <$> doesDirectoryExist (takeDirectory tree)
          assert "private tree removed" gone
          within "leader reaped" (eventually (not <$> doesDirectoryExist ("/proc" </> leader)))
          within "descendant stopped" (eventually (dead child))
          err <- B.readFile (suite </> mode </> "stderr")
          assert "partial stderr retained" ("child starting" `elem` B.lines err)
        _ -> fail ("malformed readiness file " ++ show info)
  putStrLn "PASS synthetic trial classifications and cleanup"

dump :: FilePath -> IO ()
dump evidence = forM_ ["result.json", "diagnostic", "compiled", "compiler.status", "stdout", "stderr"] $ \file -> do
  let path = evidence </> file
  present <- doesFileExist path
  when present (putStrLn file >> B.readFile path >>= B.putStrLn)

witness :: B.ByteString
witness = "ordinary expected failure"

assert :: String -> Bool -> IO ()
assert message condition = unless condition (fail message)

within :: String -> IO a -> IO a
within message action = timeout 10000000 action >>= maybe (fail message) pure

eventually :: IO Bool -> IO ()
eventually check = do
  ready <- check
  unless ready (threadDelay 10000 >> eventually check)

dead :: String -> IO Bool
dead pid = do
  result <- tryIOError (B.readFile ("/proc" </> pid </> "status"))
  case result of
    Right body -> pure (any ("State:\tZ" `B.isPrefixOf`) (B.lines body))
    Left err | isDoesNotExistError err -> pure True
             | otherwise -> ioError err

run :: FilePath -> String -> Int -> IO Outcome
run suite mode budget = do
  let evidence = suite </> mode
      executable = if mode == "launch" then evidence </> "absent-bash" else "bash"
      trial = Trial mode mode [executable, "driver.bash", mode, evidence]
        (if mode == "control" then Nothing else Just witness) budget
  createDirectory evidence
  runTrial evidence trial $ \work -> do
    when (mode == "setup") $ fail "synthetic setup error"
    let tree = work </> "tree"
    createDirectory tree
    copyFile "observe.bash" (tree </> "observe.bash")
    copyFile "test/driver.bash" (tree </> "driver.bash")
    pure tree
