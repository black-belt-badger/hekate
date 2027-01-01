module Main (main) where

import Archive (packages, unpack, versioned)
import qualified Codec.Archive.Tar as Tar
import qualified Codec.Archive.Tar.Entry as Entry
import qualified Codec.Compression.GZip as GZip
import Control.Exception (IOException)
import Control.Monad (forM_, void)
import Data.Bits ((.&.))
import qualified Data.ByteString.Lazy as L
import Data.List (isInfixOf)
import System.Directory (copyFile, createDirectory, createDirectoryIfMissing, doesDirectoryExist)
import System.Environment (getEnv, getEnvironment)
import System.FilePath ((</>), takeDirectory)
import System.IO.Error (ioeGetErrorString)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (fileMode, getFileStatus, setFileMode)
import System.Process (CreateProcess(..), proc, readCreateProcess)
import System.Timeout (timeout)
import Test.Hspec
import Verification.Archive.Inventory (sha256)

main :: IO ()
main = do
  root <- getEnv "HEKATE_SOURCE"
  record <- getEnv "HEKATE_RECORD"
  let top = versioned "triage"
      file = top ++ ".tar.gz"
      peer = top </> "app/TriagePeer.hs"
      run = top </> "run.sh"
      named path = (== path) . Entry.fromTarPathToPosixPath . Entry.entryTarPath
      regular path content = Entry.fileEntry (either error id (Entry.toTarPath False path)) content
      faults = [ ("missing", "Missing", filter (not . named peer))
               , ("duplicate", "Repeated", \xs -> xs ++ filter (named peer) xs)
               , ("changed", "DigestMismatch", map (\e -> if named peer e then regular peer L.empty else e))
               , ("unlisted", "Unlisted", (regular (top </> "test/Spec.hs") L.empty :))
               , ("escape", "Unsafe", (regular (top ++ "/../app/TriagePeer.hs") L.empty :))
               , ("wrong prefix", "Unlisted", (regular "wrong/app/TriagePeer.hs" L.empty :))
               , ("wrong type", "UnexpectedType", map (\e -> if named peer e then
                     e {Entry.entryContent = Entry.NamedPipe} else e)) ]
      fixture work transform = do
        original <- L.readFile (record </> "pkg" </> file)
        entries <- either (fail . show) pure (Tar.foldEntries (\e rest -> (e :) <$> rest) (Right []) Left (Tar.read (GZip.decompress original)))
        let raw = GZip.compress (Tar.write (transform entries))
        createDirectory (work </> "pkg")
        L.writeFile (work </> "pkg" </> file) raw
        writeFile (work </> "archives.sha256") (show (sha256 (L.toStrict raw)) ++ "  " ++ file ++ "\n")
  hspec $ do
    describe "Cabal source distributions" $
      forM_ packages $ \name -> it ("checks " ++ name ++ " against source bytes") $
        withSystemTempDirectory "sdist" $ \work ->
          void (unpack root record name (work </> name))
    describe "archive refusals before extraction" $
      forM_ faults $ \(label, reason, transform) -> it label $
        withSystemTempDirectory "sdist" $ \work -> do
          fixture work transform
          let dest = work </> "triage"
          unpack root work "triage" dest `shouldThrow` diagnostic reason
          doesDirectoryExist dest `shouldReturn` False
    describe "ArchiveModes" $ it "uses archived execute bits and runs the packaged script through Bash" $
      withSystemTempDirectory "sdist" $ \work -> do
        fixture work $ map (\e -> if named run e then e {Entry.entryPermissions = 0o644}
                                  else if named peer e then e {Entry.entryPermissions = 0o2011} else e)
        let dest = work </> "triage"
        let source = work </> "checkout"
            inventory = "packaging/inventory/triage.txt"
            triage = "examples/triage"
        createDirectoryIfMissing True (takeDirectory (source </> inventory))
        copyFile (root </> inventory) (source </> inventory)
        paths <- lines <$> readFile (root </> inventory)
        forM_ paths $ \path -> do
          let src = source </> triage </> path
          createDirectoryIfMissing True (takeDirectory src)
          copyFile (root </> triage </> path) src
          setFileMode src (if path == "run.sh" then 0o755 else 0o644)
        _ <- unpack source work "triage" dest
        forM_ [("run.sh", 0o600), ("app/TriagePeer.hs", 0o700)] $ \(name, mode) -> do
          actual <- getFileStatus (dest </> name)
          fileMode actual .&. 0o7777 `shouldBe` mode
        let stub = work </> "cabal"
        writeFile stub $ unlines ["#!/bin/bash", "set -eu", "case \"$*\" in",
          "  'build --offline -v0 exe:triage') test -f triage.cabal ;;",
          "  'list-bin -v0 exe:triage') echo /bin/echo ;;", "  *) exit 2 ;;", "esac"]
        setFileMode stub 0o700
        environ <- getEnvironment
        path <- getEnv "PATH"
        let args = ["2025-11-25","stdio","queue.db","show","T-7"]
            environment = ("PATH",work ++ ":" ++ path) : filter ((`notElem` ["PATH","MCP_DEMO_STORE"]) . fst) environ
            command = (proc "bash" ("run.sh" : args)) { cwd = Just dest, env = Just environment }
        timeout 15000000 (readCreateProcess command "") `shouldReturn` Just (unwords args ++ "\n")

diagnostic :: String -> IOException -> Bool
diagnostic reason err = reason `isInfixOf` ioeGetErrorString err
