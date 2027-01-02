{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TupleSections #-}

module QuintIR
  ( Model, Value (..), Expr (..), loadModel, definition, execute, arity
  , asBool, asSet, asEdges, scalar, fairRelation, progressClauses, monitor
  ) where

import Control.Monad (foldM, unless)
import Data.Aeson (FromJSON (..), ToJSON (..), eitherDecodeStrict', withObject, (.:))
import qualified Data.Aeson as JSON
import Data.Aeson.Types (Parser)
import Data.ByteString (ByteString)
import qualified Data.Map.Lazy as LazyMap
import qualified Data.Map.Strict as Map
import Data.Map.Strict (Map)
import qualified Data.Set as Set
import Data.Set (Set)
import Data.Text (Text)
import qualified Data.Text as Text

data Value
  = Bool Bool | Int Integer | Str Text | Record (Map Text Value)
  | Set (Set Value) | List [Value] | Tuple [Value]
  deriving (Eq, Ord, Show)

instance ToJSON Value where
  toJSON (Bool value) = toJSON value
  toJSON (Int value) = toJSON value
  toJSON (Str value) = toJSON value
  toJSON (Record fields) = toJSON fields
  toJSON (Set values) = toJSON (Set.toAscList values)
  toJSON (List values) = toJSON values
  toJSON (Tuple values) = toJSON values

scalar :: JSON.Value -> Parser Value
scalar value@(JSON.Number _) = Int <$> parseJSON value
scalar (JSON.String value) = pure (Str value)
scalar (JSON.Bool value) = pure (Bool value)
scalar _ = fail "expected a scalar Quint constant"

data Expr
  = Literal Value | Name Text | Let Text Text Expr Expr
  | Apply Text [Expr] | Lambda [Text] Expr
  deriving (Eq, Show)

instance FromJSON Expr where
  parseJSON = withObject "expression" $ \obj -> do
    kind <- obj .: "kind" :: Parser Text
    case kind of
      "bool" -> Literal . Bool <$> obj .: "value"
      "int" -> Literal . Int <$> obj .: "value"
      "str" -> Literal . Str <$> obj .: "value"
      "name" -> Name <$> obj .: "name"
      "app" -> Apply <$> obj .: "opcode" <*> obj .: "args"
      "lambda" -> Lambda <$> (obj .: "params" >>= traverse parameter) <*> obj .: "expr"
      "let" -> do
        op <- obj .: "opdef"
        Let <$> op .: "qualifier" <*> op .: "name" <*> op .: "expr" <*> obj .: "expr"
      _ -> fail ("unsupported Quint expression " ++ Text.unpack kind)
    where
      parameter = withObject "parameter" (.: "name")

data Declaration = Constant Text Text | Definition Text Text Expr | Other

instance FromJSON Declaration where
  parseJSON = withObject "declaration" $ \obj -> do
    kind <- obj .: "kind" :: Parser Text
    case kind of
      "const" -> do
        annotation <- obj .: "typeAnnotation"
        Constant <$> obj .: "name" <*> annotation .: "kind"
      "def" -> Definition <$> obj .: "name" <*> obj .: "qualifier" <*> obj .: "expr"
      "typedef" -> pure Other
      "var" -> pure Other
      _ -> fail ("unsupported Quint declaration " ++ Text.unpack kind)

newtype Document = Document [Declaration]

instance FromJSON Document where
  parseJSON = withObject "typed Quint" $ \obj -> do
    stage <- obj .: "stage" :: Parser Text
    errors <- obj .: "errors" :: Parser [JSON.Value]
    unless (stage == "typechecking" && null errors) $ fail "expected successful Quint typecheck"
    modules <- obj .: "modules"
    case modules of
      [one] -> Document <$> one .: "declarations"
      _ -> fail "expected one Quint module"

type Bindings = Map Text Value

data Model = Model Bindings (Map Text (Text, Expr)) (Map Text (Either String Value))

loadModel :: ByteString -> Bindings -> Either String Model
loadModel bytes constants = do
  Document decls <- eitherDecodeStrict' bytes
  let declared = Map.fromList [(name, kind) | Constant name kind <- decls]
      definitions = Map.fromList [(name, (qualifier, expr)) | Definition name qualifier expr <- decls]
  unless (Map.keysSet constants == Map.keysSet declared) $
    Left ("constant names differ: expected " ++ show (Map.keys declared) ++ ", got " ++ show (Map.keys constants))
  mapM_ (checkConstant declared) (Map.toList constants)
  let values = LazyMap.mapMaybe cache definitions
      cache (qualifier, expr)
        | qualifier == "val" || qualifier == "pureval" = Just (evaluate model constants expr)
        | otherwise = Nothing
      model = Model constants definitions values
  pure model
  where
    checkConstant declared (name, value) =
      let kind = case value of
            Bool _ -> "bool"
            Int _ -> "int"
            Str _ -> "str"
            _ -> ""
      in unless (Map.lookup name declared == Just kind) $
        Left ("invalid type for constant " ++ Text.unpack name)

definition :: Model -> Text -> Either String (Text, Expr)
definition (Model _ functions _) name =
  maybe (Left ("no Quint definition " ++ Text.unpack name)) Right (Map.lookup name functions)

arity :: Model -> Text -> Either String Int
arity model name = do
  (_, expr) <- definition model name
  pure $ case expr of
    Lambda params _ -> length params
    _ -> 0

execute :: Model -> Text -> [Value] -> Either String Value
execute model@(Model constants _ values) name arguments
  | null arguments, Just cached <- LazyMap.lookup name values = cached
  | otherwise = do
      (_, expr) <- definition model name
      case (expr, arguments) of
        (Lambda params body, _) | length params == length arguments ->
          evaluate model (Map.union (Map.fromList (zip params arguments)) constants) body
        (_, []) -> evaluate model constants expr
        _ -> Left ("invalid argument count for " ++ Text.unpack name)

-- Read the whole weakly fair action from the typed model. The action must
-- select one labelled successor and assign its target to the tracked machine.
fairRelation :: Model -> Either String Text
fairRelation model@(Model constants _ _) = do
  fair <- definition model "Fair"
  unless (fair == ("temporal", Apply "weakFair" [Name "advance", Name "machine"])) $
    Left "expected weak fairness on the complete advance action"
  action <- definition model "advance"
  case action of
    ("action", Let "nondet" edge (Apply "oneOf" [Apply "ite" [Name flag, yes, no]]) update)
      | update == Apply "assign" [Name "machine", Apply "item" [Name edge, Literal (Int 2)]]
      , Just (Bool reviewed) <- Map.lookup flag constants
      , Apply relation [Name "machine"] <- if reviewed then yes else no ->
        Right relation
    _ -> Left "unsupported weakly fair advance action"

progressClauses :: Model -> Text -> Either String [Text]
progressClauses model relation = do
  progress <- definition model "Progress"
  case progress of
    ("temporal", Apply "and" clauses) -> do
      names <- traverse named clauses
      pure (names ++ ["FinishR" | relation == "AdvanceR"])
    _ -> Left "expected conjunction of progress clauses"
  where
    named (Name name) = Right name
    named _ = Left "expected named progress clause"

monitor :: Model -> Text -> Value -> Either String (Bool, Bool)
monitor model@(Model constants _ _) name machine = do
  clause <- definition model name
  case clause of
    ("temporal", Apply "leadsTo" [trigger, response]) ->
      (,) <$> truth trigger <*> truth response
    _ -> Left ("expected leadsTo clause " ++ Text.unpack name)
  where
    truth expr = evaluate model (Map.insert "machine" machine constants) expr >>= asBool

evaluate :: Model -> Bindings -> Expr -> Either String Value
evaluate model env expr = case expr of
  Literal value -> Right value
  Name name -> maybe (execute model name []) Right (Map.lookup name env)
  Let qualifier name bound body | qualifier == "val" || qualifier == "pureval" -> do
    value <- ev bound
    evaluate model (Map.insert name value env) body
  Apply "ite" [condition, yes, no] -> do
    predicate <- ev condition >>= asBool
    ev (if predicate then yes else no)
  Apply "implies" [condition, consequence] -> do
    predicate <- ev condition >>= asBool
    if predicate then ev consequence else pure (Bool True)
  Apply "and" args -> Bool <$> every truth args
  Apply "or" args -> Bool . not <$> every (fmap not . truth) args
  Apply "map" [source, Lambda [param] body] ->
    Set . Set.fromList <$> (elements source >>= traverse (with param body))
  Apply "filter" [source, Lambda [param] body] -> do
    items <- elements source
    selected <- traverse (\item -> (, item) <$> (with param body item >>= asBool)) items
    pure (Set (Set.fromList [item | (True, item) <- selected]))
  Apply "forall" [source, Lambda [param] body] ->
    Bool <$> (elements source >>= every (\item -> with param body item >>= asBool))
  Apply "exists" [source, Lambda [param] body] ->
    Bool . not <$> (elements source >>= every (\item -> not <$> (with param body item >>= asBool)))
  Apply "foldl" [source, zero, Lambda [acc, item] body] -> do
    items <- ev source >>= asList
    initial <- ev zero
    foldM (\previous next ->
      evaluate model (Map.insert item next (Map.insert acc previous env)) body) initial items
  Apply opcode args -> traverse ev args >>= apply model opcode
  _ -> Left ("unsupported Quint expression " ++ show expr)
  where
    ev = evaluate model env
    truth expression = ev expression >>= asBool
    elements source = Set.toAscList <$> (ev source >>= asSet)
    with param body value = evaluate model (Map.insert param value env) body

every :: (a -> Either String Bool) -> [a] -> Either String Bool
every _ [] = Right True
every test (x : xs) = do
  pass <- test x
  if pass then every test xs else pure False

asBool :: Value -> Either String Bool
asBool (Bool value) = Right value
asBool value = Left ("expected boolean, got " ++ show value)

asSet :: Value -> Either String (Set Value)
asSet (Set value) = Right value
asSet value = Left ("expected set, got " ++ show value)

asList :: Value -> Either String [Value]
asList (List value) = Right value
asList value = Left ("expected list, got " ++ show value)

asEdges :: Value -> Either String (Set (Text, Value))
asEdges value = asSet value >>= fmap Set.fromList . traverse edge . Set.toList
  where
    edge (Tuple [Str label, target@(Record _)]) = Right (label, target)
    edge bad = Left ("expected labelled successor, got " ++ show bad)

apply :: Model -> Text -> [Value] -> Either String Value
apply model op values = case (op, values) of
  ("eq", [a, b]) -> pure (Bool (a == b))
  ("neq", [a, b]) -> pure (Bool (a /= b))
  ("iff", [Bool a, Bool b]) -> pure (Bool (a == b))
  ("not", [Bool a]) -> pure (Bool (not a))
  ("iadd", [Int a, Int b]) -> pure (Int (a + b))
  ("isub", [Int a, Int b]) -> pure (Int (a - b))
  ("imul", [Int a, Int b]) -> pure (Int (a * b))
  ("ilt", [Int a, Int b]) -> pure (Bool (a < b))
  ("ilte", [Int a, Int b]) -> pure (Bool (a <= b))
  ("igt", [Int a, Int b]) -> pure (Bool (a > b))
  ("igte", [Int a, Int b]) -> pure (Bool (a >= b))
  ("Set", items) -> pure (Set (Set.fromList items))
  ("Tup", items) -> pure (Tuple items)
  ("List", items) -> pure (List items)
  ("Rec", items) -> Record <$> fields items
  ("field", [Record record, Str name]) ->
    maybe (Left ("unknown record field " ++ Text.unpack name)) Right (Map.lookup name record)
  ("with", [Record record, Str name, value]) | Map.member name record ->
    pure (Record (Map.insert name value record))
  ("flatten", [Set sets]) -> Set . Set.unions <$> traverse asSet (Set.toList sets)
  ("contains", [Set set, item]) -> pure (Bool (Set.member item set))
  ("in", [item, Set set]) -> pure (Bool (Set.member item set))
  ("union", [Set a, Set b]) -> pure (Set (Set.union a b))
  ("exclude", [Set a, Set b]) -> pure (Set (Set.difference a b))
  ("subseteq", [Set a, Set b]) -> pure (Bool (Set.isSubsetOf a b))
  ("size", [Set a]) -> pure (Int (fromIntegral (Set.size a)))
  ("length", [List items]) -> pure (Int (fromIntegral (length items)))
  ("concat", [List a, List b]) -> pure (List (a ++ b))
  ("append", [List items, item]) -> pure (List (items ++ [item]))
  ("indices", [List items]) -> pure (Set (Set.fromAscList (map Int [0 .. fromIntegral (length items) - 1])))
  ("to", [Int first, Int lastValue]) -> pure (Set (Set.fromAscList (map Int [first .. lastValue])))
  ("range", [Int first, Int end]) -> pure (List (map Int [first .. end - 1]))
  ("nth", [List items, Int index]) -> at index items
  ("item", [Tuple items, Int index]) -> at (index - 1) items
  ("replaceAt", [List items, Int index, value]) -> do
    _ <- at index items
    let i = fromIntegral index
    pure (List (take i items ++ [value] ++ drop (i + 1) items))
  _ -> execute model op values
  where
    fields [] = pure Map.empty
    fields (Str key : value : remaining) = do
      rest <- fields remaining
      if Map.member key rest then Left "duplicate record field" else pure (Map.insert key value rest)
    fields _ = Left "invalid record fields"
    at index items
      | index >= 0 && index < fromIntegral (length items) =
          case drop (fromIntegral index) items of
            item : _ -> Right item
            [] -> Left "missing list item"
      | otherwise = Left ("Quint index out of bounds: " ++ show index)
