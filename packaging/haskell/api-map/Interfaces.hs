{-# LANGUAGE OverloadedStrings #-}
module Interfaces (checkInterfaces, exportBlock, diff) where

import Control.Monad (forM, when)
import ApiText (dequalify, normalize, readInputText)
import Data.List (sort)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import qualified Data.Text as T
import qualified Data.Text.IO as T
import Installed
import System.Directory (createDirectory)
import System.Exit (ExitCode(..))
import System.FilePath ((</>), (<.>))
import System.IO.Temp (withSystemTempDirectory)
import System.Process (readProcessWithExitCode)

type Names = M.Map T.Text [T.Text]

protocol :: T.Text
protocol = "Hekate.Shared.Protocol"

exposed :: M.Map String [T.Text]
exposed = M.fromList
  [("mcp-fourteen", ["MCP", "MCP.Host", "MCP.Shape"]),
   ("hekate-shared", ["Hekate.Shape", "Hekate.Shared", protocol]),
   ("hekate-client", ["Hekate.Client"]), ("hekate-server", ["Hekate.Server"])]

settings :: [String]
settings = ["--interactive", "-ignore-dot-ghci", "-v0", "-i", "-hide-all-packages",
            "-dppr-cols=1000000", "-fprint-explicit-foralls", "-fprint-explicit-kinds"]

publicMap :: IO (Names, Names)
publicMap = do
  input <- T.lines <$> readInputText "packaging/api-map.tsv"
  rows <- forM input $ \line -> case T.splitOn "\t" line of
    [origin, name, dest] -> pure (origin, name, dest)
    _ -> fail ("invalid API map row: " ++ T.unpack line)
  support <- map (T.takeWhile (/= '\t')) . T.lines <$> readInputText "packaging/protocol.tsv"
  let old = M.fromListWith (++) [(T.replace "Hekate" "MCP" origin, [name]) | (origin,name,_) <- rows]
      -- Host's open Settings export subsumes the abstract caller export.
      new = M.fromListWith (++) [(dest, [name]) | (origin,name,dest) <- rows, (origin,name) /= ("Hekate","Settings")]
  pure (old, M.insert protocol support (M.insertWith (++) "Hekate.Client" ["httpSessionConnection"] new))

-- The sorted lists preserve duplicates for exports and instance information.
diff :: FilePath -> String -> [T.Text] -> [T.Text] -> IO ()
diff out name before after = do
  let path = out </> name <.> "diff"
      expected = sort before
      actual = sort after
  if expected == actual then T.writeFile path "" else
    withSystemTempDirectory "hekate-interface" $ \tmp -> do
      let left = tmp </> "mapped"
          right = tmp </> "installed"
      T.writeFile left (T.unlines expected)
      T.writeFile right (T.unlines actual)
      (rc, delta, err) <- readProcessWithExitCode "diff" ["-u","--label","mapped","--label","installed",left,right] ""
      require (rc == ExitFailure 1) ("diff failed: " ++ err)
      writeFile path delta
      fail ("Installed interface changed, see " ++ name ++ ".diff")

exportBlock :: T.Text -> IO T.Text
exportBlock iface = do
  let marker = "\nexports:\n"
      (_, start) = T.breakOn marker iface
      (exports, end) = T.breakOn "\ndirect module dependencies:" (T.drop (T.length marker) start)
  require (not (T.null start || T.null end)) "missing GHC interface export section"
  pure exports

inspect :: FilePath -> FilePath -> FilePath -> Project -> Names -> IO (S.Set T.Text, [T.Text])
inspect work store out project expected = do
  let name = label project
      folder = work </> (name ++ "-inspection")
      ghci extra commands = do
        (output, err) <- checked (Just folder) "ghc" (settings ++ extra ++ flags store project) (T.unpack commands)
        require (null err && not (T.null output)) ("GHCi inspection failed: " ++ T.unpack commands ++ err)
        pure output
  createDirectory folder
  inspected <- forM (packages project) $ \package -> do
    let field key = T.strip <$> capture "ghc-pkg" ["--package-db=" ++ database project, "field", package, key, "--simple-output"]
    expectedModules <- maybe (fail ("unexpected package: " ++ package)) pure (M.lookup package exposed)
    actualModules <- T.words <$> field "exposed-modules"
    require (sort actualModules == sort expectedModules) ("unexpected exposed modules: " ++ package)
    version <- field "version"
    require (version == if name == "import" then "0.0.14.14" else "0.1.0.0") ("unexpected package version: " ++ package)
    dir <- T.unpack <$> field "import-dirs"
    entries <- forM expectedModules $ \modName -> do
      let path = dir </> T.unpack (T.replace "." "/" modName) <.> "hi"
      iface <- capture "ghc" ["--show-iface", path]
      T.writeFile (out </> T.unpack modName <.> "iface") iface
      raw <- exportBlock iface
      diff out (T.unpack modName) (M.findWithDefault [] modName expected) (map dequalify (T.lines raw))
      browse <- ghci [] (":browse " <> modName <> "\n")
      when (modName == protocol) $ do
        sig <- ghci ["-dsuppress-module-prefixes"] (":browse " <> protocol <> "\n")
        T.writeFile (out </> "protocol.api") sig
        types <- T.lines <$> readInputText "packaging/protocol.types"
        diff out "protocol-types" types (T.lines sig)
      pure (modName, raw, browse)
    pure (T.pack package <> "-" <> version <> "\n", entries)
  let surfaces = [(m,b) | (_, entries) <- inspected, (m,_,b) <- entries, m /= protocol]
      names = M.fromList [(last (T.splitOn "." typ), m <> "." <> last (T.splitOn "." typ))
                         | (m,b) <- surfaces, line <- T.lines b, Just decl <- [T.stripPrefix "type " line],
                           let (typ, suffix) = T.breakOn " " decl, " :: " `T.isPrefixOf` suffix]
      commands = ":module + " <> T.unwords (map fst surfaces) <> "\n:info! " <> T.unwords (M.elems names) <> "\n"
      reports = [header <> T.concat ["[" <> m <> "]\n" <> raw <> "\n" <> b | (m,raw,b) <- entries]
                | (header, entries) <- inspected]
  info <- ghci [] commands
  require ("instance " `T.isInfixOf` info) ("no instance information for " ++ name)
  T.writeFile (out </> name <.> "api") (T.concat reports <> info)
  pure (S.fromList (concatMap (T.lines . snd) surfaces), T.lines info)

checkInterfaces :: FilePath -> FilePath -> FilePath -> String -> Project -> Project -> IO ()
checkInterfaces work store out version original joint = do
  writeFile (out </> "api-settings.txt") (unlines [version, unwords settings])
  (old, new) <- publicMap
  (before, instances) <- inspect work store out original old
  (after, observed) <- inspect work store out joint new
  session <- case filter (T.isInfixOf ".httpSessionConnection :: ") (S.toList after) of
    [line] -> pure line
    _ -> fail "expected exactly one httpSessionConnection signature"
  diff out "api" (S.toList (S.map normalize before)) (S.toList (S.map normalize (S.delete session after)))
  diff out "instances" (map normalize instances) (map normalize observed)
  putStrLn "PASS mapped exports, constructors, signatures, roles and instances"
