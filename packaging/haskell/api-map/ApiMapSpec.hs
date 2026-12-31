{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import ApiText (dequalify, normalize, readInputText)
import qualified Data.Text as T
import qualified Data.Text.IO as T
import Interfaces (diff, exportBlock)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

main :: IO ()
main = hspec $ describe "installed API comparison" $ do
  it "reads the same map fields with LF, CRLF and CR record endings" $
    withSystemTempDirectory "map-newlines" $ \dir -> do
      let path = dir </> "api-map.tsv"
          rows = ["Hekate\texecute\tHekate.Client", "Hekate.Host\tserve\tHekate.Server"]
      mapM_ (\end -> do
        T.writeFile path (T.intercalate end rows <> end)
        (T.lines <$> readInputText path) `shouldReturn` rows) ["\n", "\r\n", "\r"]
  it "reads the export section without discarding constructor membership" $ do
    raw <- exportBlock "interface\nexports:\n  MCP.Shape.Width{MCP.Shape.Closed}\ndirect module dependencies: base\n"
    dequalify raw `shouldBe` "Width{Closed}"
  it "requires the end of the pinned GHC export section" $
    exportBlock "interface\nexports:\n  foo\n" `shouldThrow` anyIOException
  it "maps exact unit and module names, including the moved clock function" $
    normalize "mcp-fourteen-0.0.14.14:MCP.Attempt.deadlineAfter MCP.Host.Reply NotMCP.Client \"mcp-fourteen-0.0.14.14-inplace\""
      `shouldBe` "Hekate.Clock.deadlineAfter Hekate.Server.Reply NotMCP.Client \"local\""
  it "retains unrelated package qualifiers" $
    normalize "other-1.0:External.Type" `shouldBe` "other-1.0:External.Type"
  it "accepts reordered instance rows but rejects an extra copy" $
    withSystemTempDirectory "instance-control" $ \out -> do
      let expected = ["instance Eq A", "instance Show A"]
      diff out "instances" expected (reverse expected)
      T.readFile (out </> "instances.diff") `shouldReturn` ""
      diff out "instances" expected ("instance Eq A" : expected) `shouldThrow` anyIOException
      delta <- T.readFile (out </> "instances.diff")
      T.lines delta `shouldContain` ["+instance Eq A"]
