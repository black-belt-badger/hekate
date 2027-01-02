{-# LANGUAGE OverloadedStrings #-}

module Cases (runCase) where

import Control.Monad (unless, when)
import qualified Data.Aeson as JSON
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as BS
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text
import qualified Data.Text.IO as Text
import Finite (Obligations (..), explore, replay, report)
import qualified QuintIR as IR
import System.FilePath ((</>), (<.>))
import Text.Read (readMaybe)

data Case = Case
  { moduleName :: Text
  , caseConstants :: Map.Map Text IR.Value
  , obligations :: Obligations
  , expectedViolations :: Set.Set Text
  , expectedStates :: Int
  , expectedEdges :: Int
  }

-- Read the same case inventory used by the reference collector. This
-- entry point checks one case using IR emitted by the Haskell typecheck
-- command, so repeated cases can share the original compiler output.
runCase :: FilePath -> FilePath -> Text -> IO (Either String JSON.Value)
runCase irDirectory inventory key = do
  contents <- Text.readFile inventory
  case loadCase key (Text.lines contents) of
    Left err -> pure (Left err)
    Right item -> do
      bytes <- BS.readFile (irDirectory </> Text.unpack (moduleName item) <.> "json")
      pure $ do
        model <- IR.loadModel bytes (caseConstants item)
        graph <- explore model
        evidence <- report model graph (obligations item)
        checks <- parseEither (validate item) evidence
        when (key == "intake/lost") $ do
          check <- maybe (Left "missing NoLateCancel check") Right (Map.lookup "NoLateCancel" checks)
          trace <- parseEither (JSON..: "trace") check
          replay model (hiddenFields (obligations item)) key "invariant" "NoLateCancel" trace
        pure evidence

loadCase :: Text -> [Text] -> Either String Case
loadCase key input = case input of
  header : rows
    | Text.splitOn "\t" header ==
        ["id", "model", "parameters", "mutation", "invariants", "actions", "temporal", "violations", "states", "edges"] ->
      case [fields | row <- rows, let fields = Text.splitOn "\t" row, take 1 fields == [key]] of
        [[_, variant, constants, mutation, inv, act, live, failures, count, edges]] -> do
          supplied <- JSON.eitherDecodeStrict' (Text.encodeUtf8 constants) >>= parseEither (traverse IR.scalar)
          let name = case variant of
                "Reviewed" -> "Interaction"
                "Owner" -> "Delivery"
                "ShutdownSchedule" -> "Shutdown"
                _ -> variant
              hidden = case variant of
                "Interaction" -> Text.words "remote bound seen outcome settled bad receipt"
                "Delivery" -> Text.words "scope reason pending hits propagated duringRelease"
                _ -> []
              injected = Map.fromList $
                [("Mutation", IR.Str mutation) |
                  name `elem` ["Admission", "Cleanup", "Interaction", "Receipt", "Response", "Shutdown"]
                  || not (Text.null mutation)]
                ++ [("Reviewed", IR.Bool (variant == "Reviewed")) | name == "Interaction"]
                ++ [("Owner", IR.Bool (variant == "Owner")) | name == "Delivery"]
                ++ (if variant == "Shutdown"
                      then [("StopFirst", IR.Bool False), ("ReleaseResult", IR.Str ""),
                            ("StopResult", IR.Str ""), ("DisposeResult", IR.Str "")]
                      else [])
              checks = Obligations (Text.words inv) (Text.words act) (Text.words live)
                (key `elem` ["check/none", "reviewed/none"]) hidden
          unless (Map.null (Map.intersection supplied injected)) $
            Left "case supplies runner-owned constants"
          Case name (Map.union supplied injected) checks (Set.fromList (Text.words failures))
            <$> parseCount "states" count <*> parseCount "edges" edges
        [] -> Left ("unknown case " ++ Text.unpack key)
        _ -> Left ("invalid or duplicate case " ++ Text.unpack key)
  _ -> Left "unexpected Quint case inventory header"
  where
    parseCount label text = case readMaybe (Text.unpack text) of
      Just n | n >= 0 -> Right n
      _ -> Left ("invalid " ++ label ++ " count")

validate :: Case -> JSON.Value -> Parser (Map.Map Text JSON.Object)
validate item = JSON.withObject "finite report" $ \obj -> do
  exploration <- obj JSON..: "exploration"
  states <- exploration JSON..: "states"
  edges <- exploration JSON..: "edges"
  pending <- exploration JSON..: "pending" :: Parser Int
  unless (states == expectedStates item && edges == expectedEdges item && pending == 0) $
    fail ("case graph counts differ: got " ++ show (states, edges, pending))
  checks <- obj JSON..: "checks"
  outcomes <- traverse (JSON..: "result") checks
  let expected = expectedViolations item
      violated = Map.keysSet (Map.filter (== ("violated" :: Text)) outcomes)
      configured = obligations item
      names = Set.fromList (invariants configured ++ actions configured ++ temporal configured)
  unless (Map.keysSet outcomes == names && violated == expected) $
    fail ("case verdicts differ: expected violations " ++ show expected ++ ", got " ++ show violated)
  pure checks
