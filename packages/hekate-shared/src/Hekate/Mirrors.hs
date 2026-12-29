{-# LANGUAGE OverloadedStrings #-}
-- Internal projection for a supported properties-only schema fragment.
module Hekate.Mirrors (Plan, Eligibility(..), eligibility, ignoreMirrors, compilePlan, headers, matches, encodeHeader, decodeHeader) where

import Control.Monad (unless)
import Data.Aeson (Value(..),decodeStrict')
import qualified Data.Aeson.Key as K
import qualified Data.Aeson.KeyMap as KM
import qualified Data.ByteString.Base64 as Base64
import Data.Char (isAscii, isAlphaNum)
import Data.Int (Int64)
import Data.List (nub)
import Data.Maybe (catMaybes)
import Data.Scientific (toBoundedInteger)
import Data.Text (Text)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8, decodeUtf8, decodeUtf8')
import Hekate.Wire (Headers)
import Hekate.Contract (portable,integer)

data Mirror = Mirror [Text] Text Text
newtype Plan = Plan [Mirror]

compilePlan :: Value -> Either Text Plan
compilePlan = either (Left . explanation) Right . analyze
  where
    explanation (InvalidAnnotation reason) = reason
    explanation (OutsideFragment reason) = reason

data Problem = InvalidAnnotation Text | OutsideFragment Text

data Eligibility = Eligible | Invalid | Indeterminate deriving (Eq,Show)

-- Only traverse actual schema positions. Examples and enum values are data.
eligibility :: Value -> Eligibility
eligibility root
  | any (==Invalid) flags || length keys /= length (nub keys) = Invalid
  | Indeterminate `elem` flags = Indeterminate
  | otherwise = Eligible
  where
    findings = scan False True root
    keys = [T.toLower k | (_,Just k) <- findings]
    flags = map fst findings
    scan property reachable (Object o) =
      let here = case KM.lookup "x-mcp-header" o of
            Nothing -> []
            Just (String h) | property && reachable && not (T.null h) && T.all valid h &&
                KM.lookup "type" o `elem` map (Just . String) ["string","boolean","integer"] -> [(Eligible,Just h)]
            _ -> [(Invalid,Nothing)]
          visit ("properties",Object ps) = concatMap (scan True reachable) (KM.elems ps)
          visit (k,Object ps) | k `elem` ["$defs","definitions","patternProperties","dependentSchemas"] =
            concatMap (scan False False) (KM.elems ps)
          visit (k,Array xs) | k `elem` ["oneOf","anyOf","allOf","prefixItems","items"] =
            concatMap (scan False False) xs
          visit (k,x) | k `elem` ["not","if","then","else","items","additionalItems","contains","propertyNames",
                                    "additionalProperties","unevaluatedItems","unevaluatedProperties","contentSchema"] =
            scan False False x
          visit (k,_) | k `elem` ["$ref","$dynamicRef"] = [(Indeterminate,Nothing)]
          visit _ = []
      in here ++ concatMap visit (KM.toList o)
    scan _ _ _ = []

ignoreMirrors :: Value -> Value
ignoreMirrors (Object o) = Object (KM.mapWithKey descend (KM.delete "x-mcp-header" o))
  where descend "properties" (Object ps) = Object (fmap ignoreMirrors ps)
        descend _ v = v
ignoreMirrors v = v

valid :: Char -> Bool
valid c = isAscii c && (isAlphaNum c || elem c ("!#$%&'*+-.^_~|" :: String) || c == '\x60')

analyze :: Value -> Either Problem Plan
analyze root = do
  ms <- walk [] root
  let keys = [T.toLower k | Mirror _ k _ <- ms]
  unless (length keys == length (nub keys)) (Left (InvalidAnnotation "duplicate header"))
  pure (Plan ms)
  where
    walk path (Object o) = do
      case KM.lookup "description" o of
        Nothing -> pure ()
        Just (String _) -> pure ()
        _ -> Left (OutsideFragment "malformed description")
      unless (all (\k -> elem k ["type","properties","required","additionalProperties",
                  "minimum","maximum","description","x-mcp-header"]) (KM.keys o))
        (Left (OutsideFragment "outside mirror model"))
      case KM.lookup "additionalProperties" o of
        Nothing -> pure ()
        Just (Bool _) -> pure ()
        _ -> Left (OutsideFragment "schema-valued additionalProperties outside supported fragment")
      here <- case (KM.lookup "x-mcp-header" o,KM.lookup "type" o) of
        (Nothing,_) -> Right []
        (Just (String h),Just (String ty))
          | not (null path) && not (T.null h) && T.all valid h &&
            elem ty ["string","boolean","integer"] -> Right [Mirror path h ty]
        _ -> Left (InvalidAnnotation "invalid mirror declaration")
      children <- case KM.lookup "properties" o of
        Nothing -> Right []
        Just (Object ps) -> concat <$> traverse (\(k,v) -> walk (path ++ [K.toText k]) v) (KM.toList ps)
        _ -> Left (OutsideFragment "invalid properties")
      Right (here ++ children)
    walk _ _ = Left (OutsideFragment "expected schema object")

headers :: Plan -> Value -> Either Text [(Text,Text)]
headers (Plan ms) args = catMaybes <$> traverse project ms
  where
    project (Mirror path h ty) = case at path args of
      Nothing -> Right Nothing
      Just Null -> Right Nothing
      Just v -> do
        t <- render ty v
        Right (Just ("Mcp-Param-" <> h,encodeHeader t))
    at [] v = Just v
    at (p:ps) (Object o) = KM.lookup (K.fromText p) o >>= at ps
    at _ _ = Nothing
    render "string" (String t) = Right t
    render "boolean" (Bool b) = Right (if b then "true" else "false")
    render "integer" (Number n)
      | Just i <- toBoundedInteger n :: Maybe Int64 =
          T.pack . show . integer <$> portable (toInteger i)
    render _ _ = Left "wrong mirrored primitive"

encodeHeader :: Text -> Text
encodeHeader t
  | T.strip t /= t || T.any (\c -> c < ' ' || c > '~') t ||
    (T.isPrefixOf "=?base64?" t && T.isSuffixOf "?=" t) =
      "=?base64?" <> decodeUtf8 (Base64.encode (encodeUtf8 t)) <> "?="
  | otherwise = t

-- Decode exactly once. Literal sentinels must survive their outer encoding.
decodeHeader :: Text -> Maybe Text
decodeHeader t
  | Just rest <- T.stripPrefix "=?base64?" t, T.isSuffixOf "?=" t = do
      -- Strip in sequence so the delimiters cannot share a question mark.
      payload <- T.stripSuffix "?=" rest
      raw <- either (const Nothing) Just (Base64.decode (encodeUtf8 payload))
      either (const Nothing) Just (decodeUtf8' raw)
  | T.all (\c -> c >= ' ' && c <= '~') t = Just t
  | otherwise = Nothing

matches :: Plan -> Value -> Headers -> Bool
matches plan@(Plan ms) args actual = case headers plan args of
  Left _ -> False
  Right expected -> all (check expected) ms
  where
    check expected (Mirror _ suffix ty) =
      let key = "Mcp-Param-" <> suffix
          values = [v | (k,v) <- actual, T.toLower k == T.toLower key]
      in case (lookup key expected,values) of
        (Nothing,[]) -> True
        (Just encoded,[got]) -> case (decodeHeader encoded,decodeHeader got) of
          (Just x,Just y) | ty == "integer" -> case (readNumber x,readNumber y) of
            (Just a,Just b) -> a == b
            _ -> False
          (Just x,Just y) -> x == y
          _ -> False
        _ -> False
    readNumber t = case decodeStrict' (encodeUtf8 t) of
      Just (Number n) -> toBoundedInteger n :: Maybe Int64
      _ -> Nothing
