{-# LANGUAGE OverloadedStrings #-}
module MirrorsSpec (spec) where

import Data.Aeson (Value(String), object, (.=))
import qualified Data.Text as T
import Hekate.Shared.Protocol (compilePlan, decodeHeader, encodeHeader, matches)
import Test.Hspec

spec :: Spec
spec = describe "mirrored header values" $ do
  it "requires separate opening and closing delimiters" $
    decodeHeader "=?base64?=" `shouldBe` Nothing
  it "accepts plain and wrapped empty strings" $ do
    decodeHeader "" `shouldBe` Just ""
    decodeHeader "=?base64??=" `shouldBe` Just ""
  it "decodes literal sentinel text exactly once" $
    mapM_ (\value -> decodeHeader (encodeHeader value) `shouldBe` Just value)
      ["=?base64?=", "=?base64??=", "=?base64?YQ==?="]
  it "distinguishes overlapping delimiters from an empty string in a mirror" $ do
    let field = object ["type" .= String "string", "x-mcp-header" .= String "X"]
        schema = object ["type" .= String "object", "properties" .= object ["x" .= field]]
        args = object ["x" .= String ""]
    case compilePlan schema of
      Left err -> expectationFailure (T.unpack err)
      Right plan -> do
        let agrees value = matches plan args [("Mcp-Param-X", value)]
        agrees "" `shouldBe` True
        agrees "=?base64??=" `shouldBe` True
        agrees "=?base64?=" `shouldBe` False
