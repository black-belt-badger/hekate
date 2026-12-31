{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Data.Aeson (Object, Value(..), eitherDecodeStrict', encode)
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import Data.List (isInfixOf)
import OwnerResults (checkResults)
import Paths_hekate_owner_results (getDataFileName)
import System.IO.Error (ioeGetErrorString)
import Test.Hspec

main :: IO ()
main = do
  archive <- getDataFileName "fixtures/owner.jsonl"
  rows <- B.lines <$> B.readFile archive
  (first, rest) <- case rows of
    row : more -> pure (row, more)
    [] -> fail "empty archived fixture"
  obj <- either fail pure (eitherDecodeStrict' first :: Either String Object)
  let changed f = L.toStrict (encode (f obj)) : rest
      rejects input reason = checkResults input `shouldThrow` (isInfixOf reason . ioeGetErrorString)
  hspec $ describe "archived owner results" $ do
    it "accepts the 32 archived records in either order" $ do
      length rows `shouldBe` 32
      checkResults rows
      checkResults (reverse rows)
    it "rejects a missing case" $ rejects rest "missing owner cases"
    it "rejects a repeated case even with 32 rows" $
      rejects (first : first : drop 1 rest) "duplicate owner case"
    mapM_ (\(key, value) ->
      it ("rejects an unknown " ++ show key) $
        rejects (changed (K.insert key value)) "unexpected owner case")
      [("profile", String "unknown"), ("cap", Number 2), ("scenario", String "other")]
    mapM_ (\(key, value) ->
      it ("rejects " ++ show key ++ " = " ++ show value) $
        rejects (changed (K.insert key value)) (show key))
      [("killed", Bool False), ("poolOpenAtReturn", Bool False),
       ("reservationHeld", Bool True), ("replies", Number 1), ("replies", Bool False)]
    -- Supply literal JSON numbers so the encoder cannot normalize the test input.
    let withCap number = ("{\"cap\":" <> number <> "," <>
                          B.tail (L.toStrict (encode (K.delete "cap" obj)))) : rest
    it "accepts an equivalent capability in scientific notation" $
      checkResults (withCap "10e-1")
    mapM_ (\number ->
      it ("rejects an out-of-range capability exponent in " ++ B.unpack number) $
        checkResults (withCap number) `shouldThrow` anyIOException)
      ["1e18446744073709551616", "1e-18446744073709551616"]
    it "rejects a killed verdict for the truncated case" $ do
      let markKilled row = do
            record <- eitherDecodeStrict' row
            pure $ if K.lookup "scenario" record == Just (String "truncated")
              then L.toStrict (encode (K.insert "killed" (Bool True) record))
              else row
      altered <- either fail pure (traverse markKilled rows)
      rejects altered "killed"
    it "requires the recorded reservation outcome" $
      rejects (changed (K.delete "reservationHeld")) "missing"
    it "rejects duplicate verdict fields" $
      rejects (("{\"replies\":1," <> B.drop 1 first) : rest) "duplicate"
    it "rejects a malformed record" $ checkResults ("{" : rest) `shouldThrow` anyIOException
