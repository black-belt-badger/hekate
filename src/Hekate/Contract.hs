{-# LANGUAGE DataKinds, RoleAnnotations, OverloadedStrings, TypeFamilies, TypeOperators #-}
-- The experiment supports named products of Text and Portable only.
module Hekate.Contract
  ( noArguments, textField, numberField, combine, convert, Portable, portable, integer, Record, record, schema, fields, pack, unpack, unpackAt
  , Width(..), Revision(..), Tool, tool, name, description, input, output
  ) where

import Control.DeepSeq (NFData(..))
import Data.Aeson (Value(..), object, (.=))
import qualified Data.Aeson.Key as K
import qualified Data.Aeson.KeyMap as KM
import Data.Char (isAscii, isAlphaNum)
import Data.List (sort)
import Data.Proxy (Proxy(..))
import Data.Scientific (toBoundedInteger)
import Data.Int (Int64)
import Data.Text (Text)
import qualified Data.Text as T
import GHC.Generics

data Revision = November2025 | July2026 deriving (Eq,Show,Generic)
instance NFData Revision
data Width = Closed | Project deriving (Eq,Show)
newtype Portable = Portable Int64 deriving (Eq,Show)
instance NFData Portable where rnf (Portable n) = rnf n

limit :: Integer
limit = 9007199254740991

portable :: Integer -> Either Text Portable
portable n | abs n <= limit = Right (Portable (fromInteger n))
           | otherwise = Left "outside portable integer range"

integer :: Portable -> Integer
integer (Portable n) = toInteger n

class Scalar a where
  shape :: Proxy a -> Value
  emit :: a -> Value
  readScalar :: Value -> Either Text a

instance Scalar Text where
  shape _ = object ["type" .= String "string"]
  emit = String
  readScalar (String t) = Right t
  readScalar _ = Left "expected text"

instance Scalar Portable where
  shape _ = object ["type" .= String "integer", "minimum" .= negate limit, "maximum" .= limit]
  emit = Number . fromInteger . integer
  readScalar (Number n) | Just i <- toBoundedInteger n :: Maybe Int64 = portable (toInteger i)
  readScalar _ = Left "expected integer"

type Entries = [(Text,Value)]
class Product f where
  props :: Proxy f -> Entries
  putRow :: f p -> Entries
  getRow :: KM.KeyMap Value -> Either ([Text],Text) (f p)

instance Product U1 where
  props _ = []
  putRow U1 = []
  getRow _ = Right U1

instance Product f => Product (D1 m f) where
  props _ = props (Proxy @f)
  putRow (M1 a) = putRow a
  getRow o = M1 <$> getRow o
instance Product f => Product (C1 m f) where
  props _ = props (Proxy @f)
  putRow (M1 a) = putRow a
  getRow o = M1 <$> getRow o
instance (Product a, Product b) => Product (a :*: b) where
  props _ = props (Proxy @a) ++ props (Proxy @b)
  putRow (a :*: b) = putRow a ++ putRow b
  getRow o = (:*:) <$> getRow o <*> getRow o
instance (Selector m, Scalar a) => Product (S1 m (Rec0 a)) where
  props _ = [(T.pack (selName (undefined :: S1 m (Rec0 a) ())),shape (Proxy @a))]
  putRow r@(M1 (K1 a)) = [(T.pack (selName r),emit a)]
  getRow o = do
    let k = T.pack (selName (undefined :: S1 m (Rec0 a) ()))
    v <- maybe (Left ([k],"missing property")) Right (KM.lookup (K.fromText k) o)
    M1 . K1 <$> either (\e -> Left ([k],e)) Right (readScalar v)

type role Record nominal
data Record a = Record Entries (a -> Entries) (KM.KeyMap Value -> Either ([Text],Text) a)

record :: forall a. (Generic a, Product (Rep a)) => [Text] -> Either Text (Record a)
record declared
  | any T.null keys || sort declared /= sort keys = Left "wire names differ from selectors"
  | otherwise = Right (Record ps (putRow . from) (fmap to . getRow))
  where
    ps = props (Proxy @(Rep a))
    keys = map fst ps

fields :: Record a -> [Text]
fields (Record ps _ _) = map fst ps

asObject :: Entries -> Value
asObject ps = object [K.fromText k .= v | (k,v) <- ps]

schema :: Record a -> Value
schema r@(Record ps _ _) = object
  ["type" .= String "object","properties" .= asObject ps,"required" .= fields r,
   "additionalProperties" .= False]

pack :: Record a -> a -> Value
pack (Record _ render _) = asObject . render

unpack :: Width -> Record a -> Value -> Either Text a
unpack width r = either (\(path,msg) -> Left (T.intercalate "." path <> " " <> msg)) Right . unpackAt width r

unpackAt :: Width -> Record a -> Value -> Either ([Text],Text) a
unpackAt width r@(Record _ _ parse) (Object o)
  | width == Closed, k:_ <- filter (`notElem` fields r) (map K.toText (KM.keys o)) =
      Left ([k],"unexpected property")
  | otherwise = parse o
unpackAt _ _ _ = Left ([],"expected an object")

type role Tool nominal nominal
data Tool i o = Tool Text Text (Record i) (Record o)
name :: Tool i o -> Text
name (Tool n _ _ _) = n
description :: Tool i o -> Text
description (Tool _ d _ _) = d
input :: Tool i o -> Record i
input (Tool _ _ i _) = i
output :: Tool i o -> Record o
output (Tool _ _ _ o) = o

tool :: Text -> Text -> Record i -> Record o -> Either Text (Tool i o)
tool n d i o
  | T.null n || T.length n > 128 || T.any invalid n = Left "invalid local name"
  | otherwise = Right (Tool n d i o)
  where invalid c = not (isAscii c && (isAlphaNum c || elem c ("_.-" :: String)))

-- A wire product does not require Generic or Haskell selector names.
noArguments :: Record ()
noArguments = Record [] (const []) (const (Right ()))

one :: forall a. Scalar a => Text -> Record a
one key = Record [(key,shape (Proxy @a))] (\a -> [(key,emit a)]) $ \o ->
  case KM.lookup (K.fromText key) o of
    Nothing -> Left ([key],"missing property")
    Just v -> either (\msg -> Left ([key],msg)) Right (readScalar v)

textField :: Text -> Record Text
textField = one
numberField :: Text -> Record Portable
numberField = one

combine :: Record a -> Record b -> Either Text (Record (a,b))
combine (Record p emitA getA) (Record q emitB getB)
  | any (\(k,_) -> k `elem` map fst q) p = Left "duplicate property"
  | otherwise = Right (Record (p++q) (\(a,b) -> emitA a ++ emitB b) (\o -> (,) <$> getA o <*> getB o))

convert :: (a -> b) -> (b -> a) -> Record a -> Record b
convert fromWire toWire (Record p render parse) = Record p (render . toWire) (fmap fromWire . parse)
