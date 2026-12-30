module ProjectPlan (projectPackages, verifyPlan) where

import Control.Monad (forM, unless)
import Data.List (isPrefixOf, sort)
import qualified Data.Map.Strict as M
import System.FilePath ((</>))
import Verification.Cabal.Origin (Expected(FromCheckout), verifyOrigin)
import Verification.Cabal.Plan

projectPackages :: String -> IO [String]
projectPackages label = case label of
  "shared" -> pure [shared]
  "client" -> pure [shared, client]
  "server" -> pure [shared, server]
  "triage" -> pure [shared, client, "triage"]
  "joint"  -> pure [shared, client, server]
  _ -> fail ("unknown project: " ++ label)
  where
    shared = "hekate-shared"
    client = "hekate-client"
    server = "hekate-server"

verifyPlan :: FilePath -> [String] -> FilePath -> IO (M.Map String FilePath)
verifyPlan root expected path = do
  plan <- readPlanAt root path
  let allUnits = M.elems (units plan)
      forbidden = ["hekate", "mcp-fourteen", "mcp-client", "mcp-server", "mcp-protocol"]
      obsolete = filter (`elem` forbidden) (map packageName allUnits)
      relevant u = "hekate-" `isPrefixOf` packageName u || packageName u == "triage"
                   || buildStyle u == Just Local || case origin u of
                        Checkout _ -> True
                        _ -> False
      selected = filter relevant allUnits
      observed = sort (map packageName selected)
  unless (null obsolete) (fail ("obsolete plan packages: " ++ show obsolete))
  unless (observed == sort expected) (fail ("unexpected project packages: " ++ show observed))
  fmap M.fromList $ forM selected $ \u -> do
    let name = packageName u
        (version, target) = if name == "triage" then ("0.2.0.14","exe:triage") else ("0.1.0.0","lib")
    unless (map componentName (components u) == [target]) (fail ("wrong component for " ++ name))
    let extractionPath = root </> name
    verified <- verifyOrigin u version (FromCheckout extractionPath)
    case verified of
      Checkout actual -> do
        -- Canonicalizing the expected extraction path would follow the same symlink.
        unless (actual == extractionPath) (fail ("redirected checkout: " ++ name ++ " resolved to " ++ actual))
        pure (name, actual)
      _ -> fail ("expected checkout for " ++ name)
