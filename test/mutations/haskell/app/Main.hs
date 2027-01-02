{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Concurrent (myThreadId, throwTo)
import Control.Exception (AsyncException(UserInterrupt), IOException, bracket, displayException, try)
import Control.Monad (forM_, unless, when)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as B
import Data.List (isPrefixOf, partition)
import Data.Maybe (fromMaybe)
import System.Directory (canonicalizePath, copyFile, createDirectory, createDirectoryIfMissing,
                         createFileLink, executable, getPermissions)
import System.Environment (getArgs, lookupEnv)
import System.Exit (ExitCode(ExitSuccess), die)
import System.FilePath ((</>), addTrailingPathSeparator, isRelative, makeRelative, takeDirectory)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Signals (Handler(Catch), installHandler, sigTERM)
import System.Process (CreateProcess(cwd), proc)
import Trial (Outcome(Detected, Passed), Trial(..), replaceOnce, runLogged, runTrial)
import Verification.Process.Interactive (ChildTimeout, communicate, withChild)

data Edit = Edit FilePath B.ByteString B.ByteString

fixtures :: [(String, String, String, Edit)]
fixtures =
  [ ("01", "initial generation", "observer generation zero",
      Edit "packages/hekate-client/src/Hekate/Client/Engine.hs"
        "generationOf (Observer n _ _) = n" "generationOf (Observer n _ _) = max 1 n")
  , ("02", "negative tariff", "reject negative tariff",
      Edit "test/integration/source/fixtures/QuoteTerms.hs"
        "integer n <= 0 || integer (unitPrice t) < 0" "integer n <= 0")
  , ("03", "progress text", "text and number progress tokens",
      Edit "packages/hekate-shared/src/Hekate/Wire.hs"
        "validToken (String _) = True" "validToken (String _) = False")
  ]

main :: IO ()
main = do
  args <- getArgs
  case args of
    [source, evidencePath] -> do
      owner <- myThreadId
      let handler = installHandler sigTERM (Catch (throwTo owner UserInterrupt)) Nothing
      bracket handler (\previous -> installHandler sigTERM previous Nothing) $ \_ ->
        pilot source evidencePath
    _ -> die "usage: hekate-mutation-trial CHECKOUT NEW_EVIDENCE_DIRECTORY"

pilot :: FilePath -> FilePath -> IO ()
pilot source evidencePath = do
  root <- canonicalizePath source
  evidence <- canonicalizePath evidencePath
  when (isRelative (makeRelative root evidence)) $
    die "evidence must be outside the checkout"
  createDirectory evidence
  let paths = [helperDir, "packages", "test/integration"]
      list = (proc "git" (["ls-files", "-z", "--cached", "--"] ++ paths)) {cwd = Just root}
  (status, (names, err)) <- withChild 5000000 list (`communicate` BS.empty)
  unless (status == ExitSuccess) $ die (B.unpack err)
  let inputs = map B.unpack (filter (not . BS.null) (B.split '\0' names))
      (helperInputs, detectorInputs) = partition (isPrefixOf (addTrailingPathSeparator helperDir)) inputs
  withSystemTempDirectory "hekate-helper" $ \prepared -> do
    helper <- prepareHelper root helperInputs (evidence </> "setup") prepared
    let run ident title witness edit wanted = do
          let trial = Trial ident title ["bash", "test/integration/source.sh", "--generation-progress-only"]
                witness 100000000
              dest = evidence </> ident
          createDirectory dest
          result <- runTrial dest trial (snapshot root detectorInputs helper edit dest)
          putStrLn (ident ++ " " ++ title ++ " " ++ show result)
          unless (result == wanted) $ die ("trial failed; see " ++ dest)
    run "control" "unchanged source" Nothing Nothing Passed
    forM_ fixtures $ \(ident, title, assertion, edit) ->
      run ident title (Just (B.pack ("ten: user error (" ++ assertion ++ ")"))) (Just edit) Detected

helperDir :: FilePath
helperDir = "packaging/haskell"

prepareHelper :: FilePath -> [FilePath] -> FilePath -> FilePath -> IO FilePath
prepareHelper root inputs evidence prepared = do
  createDirectory evidence
  jobs <- fromMaybe "2" <$> lookupEnv "BUILD_JOBS"
  let bin = prepared </> "bin"
      helper = bin </> "hekate-projects"
      args = ["--stack-yaml", helperDir </> "stack.yaml", "--system-ghc", "--no-install-ghc",
              "--lock-file", "error-on-write", "--work-dir", ".stack-work",
              "--local-bin-path", bin, "-j" ++ jobs, "build", "--copy-bins",
              "hekate-packaging-tests:exe:hekate-projects"]
      build = (proc "stack" args) {cwd = Just prepared}
      abort message = do
        writeFile (evidence </> "diagnostic") (message ++ "\n")
        die ("helper setup failed; see " ++ evidence)
  writeFile (evidence </> "command") (unwords ("stack" : args) ++ "\n")
  result <- try @IOException $ do
    copyInputs root prepared inputs
    try @ChildTimeout (runLogged evidence 600000000 build)
  case result of
    Left err -> abort (displayException err)
    Right (Left _) -> abort "hekate-projects build timed out after 600 seconds"
    Right (Right status) -> do
      writeFile (evidence </> "exit") (show status ++ "\n")
      unless (status == ExitSuccess) $ abort ("hekate-projects build: " ++ show status)
      permissions <- try @IOException (getPermissions helper)
      case permissions of
        Left err -> abort (displayException err)
        Right mode -> unless (executable mode) $ abort ("helper is not executable: " ++ helper)
      pure helper

copyInputs :: FilePath -> FilePath -> [FilePath] -> IO ()
copyInputs root tree files =
  forM_ files $ \path -> do
    createDirectoryIfMissing True (takeDirectory (tree </> path))
    copyFile (root </> path) (tree </> path)

snapshot :: FilePath -> [FilePath] -> FilePath -> Maybe Edit -> FilePath -> FilePath -> IO FilePath
snapshot root files helper edit evidence work = do
  let tree = work </> "tree"
      launcher = tree </> helperDir </> "projects"
  copyInputs root tree files
  -- The detector passes --store-package-db directly to the unchanged helper
  -- executable. Stack's work directory stays at the stable setup path.
  createDirectoryIfMissing True (takeDirectory launcher)
  createFileLink helper launcher
  copyFile (root </> "test/mutations/haskell/observe.bash") (tree </> "observe.bash")
  forM_ edit $ \(Edit path old new) -> do
    let target = tree </> path
    original <- BS.readFile target
    changed <- either (fail . ((path ++ ": ") ++)) pure (replaceOnce old new original)
    BS.writeFile target changed
    writeFile (evidence </> "edit.path") (path ++ "\n")
    BS.writeFile (evidence </> "edit.before") original
    BS.writeFile (evidence </> "edit.after") changed
  pure tree
