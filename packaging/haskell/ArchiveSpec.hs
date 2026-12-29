module Main (main) where

import qualified Codec.Archive.Tar as Tar
import qualified Codec.Archive.Tar.Entry as Entry
import qualified Codec.Compression.GZip as GZip
import Control.Monad (forM, forM_, unless)
import Data.Bits ((.&.))
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.List (nub, sort)
import System.Environment (getEnv)
import System.FilePath.Posix ((</>))
import System.IO (IOMode(ReadMode), withBinaryFile)
import System.Posix.Files (getSymbolicLinkStatus, isRegularFile)
import Test.Hspec
import Verification.Archive.Inventory

main :: IO ()
main = do
  root <- getEnv "HEKATE_SOURCE"
  archives <- getEnv "HEKATE_SDISTS"
  hspec $ describe "Cabal source distributions" $
    forM_ ["hekate-shared", "hekate-client", "hekate-server", "triage"] $ \name ->
      it ("matches the checked-in inventory and source bytes for " ++ name) $ do
        let triage = name == "triage"
            prefix = name ++ if triage then "-0.2.0.14" else "-0.1.0.0"
            source = root </> (if triage then "examples" else "packages") </> name
        paths <- lines <$> readFile (root </> "packaging/inventory" </> name ++ ".txt")
        paths `shouldBe` sort (nub paths)
        expected <- forM paths $ \path -> do
          unless (validPath path) (fail ("invalid inventory path: " ++ path))
          let file = source </> path
          getSymbolicLinkStatus file >>= (\status -> isRegularFile status `shouldBe` True)
          bytes <- B.readFile file
          pure (Expected (prefix </> path) (sha256 bytes) Nothing)
        members <- readMembers (archives </> prefix ++ ".tar.gz")
        compareInventory expected members `shouldBe` []

-- This check only observes headers and bytes. The packaging driver owns extraction.
readMembers :: FilePath -> IO [Member]
readMembers archive = do
  let compressedLimit = 1024 * 1024
      expandedLimit = 4 * 1024 * 1024
  raw <- withBinaryFile archive ReadMode (\h -> B.hGet h (compressedLimit + 1))
  unless (B.length raw <= compressedLimit) (fail "compressed archive limit exceeded")
  let contents = L.take (expandedLimit + 1) (GZip.decompress (L.fromStrict raw))
  unless (L.length contents <= expandedLimit) (fail "expanded archive limit exceeded")
  collect (256 :: Int) (Tar.read contents)
  where
    collect _ Tar.Done = pure []
    collect _ (Tar.Fail err) = fail (show err)
    collect 0 (Tar.Next _ _) = fail "archive entry limit exceeded"
    collect remaining (Tar.Next entry rest) = do
      let path = Entry.fromTarPathToPosixPath (Entry.entryTarPath entry)
          member = case Tar.entryContent entry of
            Tar.Directory -> Directory path
            Tar.NormalFile body _ -> Regular path (sha256 (L.toStrict body))
              (Entry.entryPermissions entry .&. 0o111 /= 0)
            _ -> Unsupported path
      (member :) <$> collect (remaining - 1) rest
