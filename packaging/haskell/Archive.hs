{-# LANGUAGE OverloadedStrings #-}
module Archive (packages, versioned, unpack, packageFiles) where

import qualified Codec.Archive.Tar as Tar
import qualified Codec.Archive.Tar.Entry as Entry
import qualified Codec.Compression.GZip as GZip
import Control.Monad (forM, unless)
import Data.Aeson (Value, object, (.=))
import Data.Bits ((.&.))
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.List (nub, sort, sortOn)
import System.Directory (createDirectory, createDirectoryIfMissing, listDirectory)
import System.FilePath.Posix ((</>), takeDirectory)
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.Posix.Files (getSymbolicLinkStatus, isRegularFile, setFileMode)
import Verification.Archive.Inventory

packages :: [String]
packages = ["hekate-shared", "hekate-client", "hekate-server", "triage"]

versioned :: String -> String
versioned name = name ++ if name == "triage" then "-0.2.0.14" else "-0.1.0.0"

packageFiles :: FilePath -> IO ()
packageFiles record = do
  members <- listDirectory (record </> "pkg")
  unless (sort members == sort [versioned name ++ ".tar.gz" | name <- packages])
    (fail "unexpected archive set")
  rows <- lines <$> readFile (record </> "archives.sha256")
  unless (length rows == length packages) (fail "unexpected digest ledger length")

-- Validate the same bounded buffers that will supply the extracted bytes.
-- Create a fresh private destination only after the whole inventory passes.
unpack :: FilePath -> FilePath -> String -> FilePath -> IO Value
unpack root record name dest = do
  unless (name `elem` packages) (fail "unknown package")
  let prefix = versioned name
      file = prefix ++ ".tar.gz"
      source = root </> (if name == "triage" then "examples" else "packages") </> name
  paths <- lines <$> readFile (root </> "packaging/inventory" </> name ++ ".txt")
  unless (paths == sort (nub paths)) (fail "unordered or duplicate source inventory")
  expected <- forM paths $ \path -> do
    unless (validPath path) (fail ("invalid inventory path: " ++ path))
    let origin = source </> path
    status <- getSymbolicLinkStatus origin
    unless (isRegularFile status) (fail ("expected regular source file: " ++ origin))
    bytes <- B.readFile origin
    pure (Expected (prefix </> path) (sha256 bytes) Nothing)
  let limit = 1024 * 1024
  raw <- withBinaryFile (record </> "pkg" </> file) ReadMode (\h -> B.hGet h (limit + 1))
  unless (B.length raw <= limit) (fail "compressed archive limit exceeded")
  ledger <- lines <$> readFile (record </> "archives.sha256")
  let digest = show (sha256 raw)
  unless (length (filter (== digest ++ "  " ++ file) ledger) == 1)
    (fail ("archive digest mismatch: " ++ file))
  let expandedLimit = 4 * 1024 * 1024
      contents = L.take (expandedLimit + 1) (GZip.decompress (L.fromStrict raw))
  unless (L.length contents <= expandedLimit) (fail "expanded archive limit exceeded")
  entries <- collect (256 :: Int) (Tar.read contents)
  let problems = compareInventory expected (map observe entries)
  unless (null problems) (fail (show problems))
  createDirectory dest
  rows <- forM (sortOn pathOf entries) $ \entry -> case Tar.entryContent entry of
    Tar.NormalFile body _ -> do
      let path = drop (length prefix + 1) (pathOf entry)
          target = dest </> path
          bytes = L.toStrict body
      createDirectoryIfMissing True (takeDirectory target)
      B.writeFile target bytes
      setFileMode target (if executable entry then 0o700 else 0o600)
      pure [object ["path" .= path, "bytes" .= B.length bytes, "sha256" .= show (sha256 bytes)]]
    _ -> pure []
  pure (object ["archive" .= file, "bytes" .= B.length raw, "sha256" .= digest,
                "inventory" .= concat rows])
  where
    collect _ Tar.Done = pure []
    collect _ (Tar.Fail err) = fail (show err)
    collect 0 (Tar.Next _ _) = fail "archive entry limit exceeded"
    collect remaining (Tar.Next entry rest) = (entry :) <$> collect (remaining - 1) rest
    pathOf = Entry.fromTarPathToPosixPath . Entry.entryTarPath
    executable entry = Entry.entryPermissions entry .&. 0o111 /= 0
    observe entry = case Tar.entryContent entry of
      Tar.Directory -> Directory path
      Tar.NormalFile body _ -> Regular path (sha256 (L.toStrict body)) (executable entry)
      _ -> Unsupported path
      where path = pathOf entry
