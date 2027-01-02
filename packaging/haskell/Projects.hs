{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Archive (packageFiles, unpack)
import Control.Monad (forM, forM_, unless)
import Data.Aeson (Value, eitherDecode', eitherDecodeFileStrict', encode, withObject, (.:))
import Data.Aeson.Types (parseEither)
import qualified Data.ByteString.Lazy.Char8 as L
import qualified Data.Map.Strict as M
import Data.Maybe (fromMaybe)
import ProjectPlan (projectPackages, verifyPlan)
import Verification.Cabal.Plan (readPlanAt, select, unitId)
import System.Directory (canonicalizePath, copyFile, createDirectory, getCurrentDirectory)
import System.Environment (getArgs, getEnvironment, lookupEnv)
import System.Exit (ExitCode(ExitSuccess), die)
import System.FilePath ((</>))
import System.Process (CreateProcess(cwd, env), proc, waitForProcess, withCreateProcess)

writeReport :: FilePath -> M.Map String String -> IO ()
writeReport path value = L.writeFile path (encode value <> "\n")

build :: FilePath -> FilePath -> FilePath -> FilePath -> String -> IO ()
build source record work out label = do
  names <- projectPackages label
  let root = work </> label
      report suffix = out </> (label ++ "-" ++ suffix ++ ".json")
  createDirectory root
  inputs <- forM names $ \name -> do
    inventory <- unpack source record name (root </> name)
    expected <- eitherDecodeFileStrict' (record </> (name ++ ".inventory.json")) >>= either fail pure
    unless (inventory == (expected :: Value)) (fail ("inventory mismatch: " ++ name))
    digest <- either fail pure (parseEither (withObject "inventory" (.: "sha256")) inventory)
    pure (name, digest)
  writeReport (report "inputs") (M.fromList inputs)
  writeFile (root </> "cabal.project") $ unlines $
    ["packages: " ++ unwords (map ("./" ++) names), "index-state: 2026-12-08T00:00:00Z", "optimization: False"] ++
    concatMap (\name -> ["", "package " ++ name, "  ghc-options: -Wall -Werror"]) names
  jobs <- fromMaybe "2" <$> lookupEnv "BUILD_JOBS"
  -- Stack adds its package path to executable launches. Cabal selects its
  -- own package database for each isolated consumer.
  cabalEnv <- filter ((/= "GHC_PACKAGE_PATH") . fst) <$> getEnvironment
  let command = proc "cabal" ["build","--offline","--project-file=cabal.project","-j" ++ jobs,"all"]
  result <- withCreateProcess command {cwd = Just root, env = Just cabalEnv} $ \_ _ _ child -> waitForProcess child
  unless (result == ExitSuccess) (fail ("cabal build " ++ label ++ ": " ++ show result))
  copyFile (root </> "dist-newstyle/cache/plan.json") (report "plan")
  roots <- verifyPlan root names (report "plan")
  writeReport (report "roots") roots
  putStrLn ("Verified isolated plan " ++ label ++ " " ++ show roots)

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--store-package-db"] -> do
      input <- L.getContents
      let storePath = withObject "cabal path" $ \obj -> obj .: "compiler" >>= (.: "store-path")
      path <- either die pure (eitherDecode' input >>= parseEither storePath)
      putStrLn (path ++ "/package.db")
    ["--installed-unit-ids", root, path] -> do
      plan <- readPlanAt root path
      names <- projectPackages "joint"
      selected <- either die pure (traverse (\name -> select plan name "lib") names)
      mapM_ (putStrLn . unitId . fst) selected
    record:work:out:labels@(_:_) -> do
      source <- getCurrentDirectory
      records <- canonicalizePath record
      workspace <- canonicalizePath work
      output <- canonicalizePath out
      packageFiles records
      forM_ labels (build source records workspace output)
    _ -> die "usage: hekate-projects --store-package-db | --installed-unit-ids ROOT PLAN | RECORD WORK OUTPUT PROJECT..."
