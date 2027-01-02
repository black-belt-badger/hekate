{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import qualified Cases
import Control.Exception (IOException, displayException, try)
import qualified Data.Aeson as JSON
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as Lazy
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import Finite (Obligations (..))
import qualified Finite
import qualified QuintIR as IR
import System.Environment (getArgs)
import System.Exit (die)
import System.IO (hPutStrLn, stderr)
import Verification.Quint (TypecheckResult (..), typecheckModel)

data Request = Request (Map.Map Text IR.Value) Obligations

instance JSON.FromJSON Request where
  parseJSON = JSON.withObject "finite check" $ \obj -> do
    constants <- obj JSON..: "constants" >>= traverse IR.scalar
    obligations <- Obligations <$> obj JSON..: "invariants" <*> obj JSON..: "actions"
      <*> (obj JSON..:? "temporal" JSON..!= [])
      <*> (obj JSON..:? "withoutFairness" JSON..!= False)
      <*> (obj JSON..:? "hidden" JSON..!= [])
    pure (Request constants obligations)

main :: IO ()
main = getArgs >>= run
  where
    run ["typecheck", source, output, diagnostics] = do
      checked <- check source diagnostics
      BS.writeFile output (typedJSON checked)
    run ["explore", source, request, output, diagnostics] = do
      checked <- check source diagnostics
      exploreTyped (typedJSON checked) request output
    run ["explore-ir", typed, request, output] = do
      bytes <- BS.readFile typed
      exploreTyped bytes request output
    run ["case", irDirectory, inventory, key, output] = do
      evidence <- Cases.runCase irDirectory inventory (Text.pack key) >>= orDie
      Lazy.writeFile output (JSON.encode evidence)
    run ["replay", typed, request, key, kind, property, witness] = do
      bytes <- BS.readFile typed
      Request constants obligations <- readJSON request
      path <- readJSON witness
      orDie $ do
        model <- IR.loadModel bytes constants
        Finite.replay model (hiddenFields obligations) (Text.pack key) (Text.pack kind) (Text.pack property) path
    run _ = die $ unlines
      [ "Usage: hekate-quint typecheck SOURCE TYPED-JSON DIAGNOSTICS"
      , "       hekate-quint explore SOURCE REQUEST REPORT DIAGNOSTICS"
      , "       hekate-quint explore-ir TYPED-JSON REQUEST REPORT"
      , "       hekate-quint case IR-DIRECTORY INVENTORY CASE REPORT"
      , "       hekate-quint replay TYPED-JSON REQUEST CASE KIND PROPERTY WITNESS"
      ]

exploreTyped :: BS.ByteString -> FilePath -> FilePath -> IO ()
exploreTyped bytes request output = do
  Request constants obligations <- readJSON request
  answer <- orDie $ do
    model <- IR.loadModel bytes constants
    graph <- Finite.explore model
    Finite.report model graph obligations
  Lazy.writeFile output (JSON.encode answer)

readJSON :: JSON.FromJSON a => FilePath -> IO a
readJSON path = do
  bytes <- BS.readFile path
  orDie (JSON.eitherDecodeStrict' bytes)

orDie :: Either String a -> IO a
orDie = either die pure

check :: FilePath -> FilePath -> IO TypecheckResult
check source diagnostics = do
  result <- try (typecheckModel source)
  case result of
    Left err -> do
      writeFile diagnostics (displayException (err :: IOException) ++ "\n")
      hPutStrLn stderr (displayException err)
      die "Quint typecheck failed"
    Right checked -> do
      BS.writeFile diagnostics (typecheckDiagnostics checked)
      pure checked
