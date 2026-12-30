{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Exception (IOException)
import Control.Monad (filterM, forM, forM_, unless)
import Data.Char (isAlphaNum)
import Data.List (isPrefixOf, sort)
import qualified Data.Text as T
import qualified Data.Text.Encoding as UTF8
import qualified Data.Text.IO as Text
import Network.HTTP.Types.URI (urlDecode)
import System.Directory
import System.Environment (getEnv)
import System.Exit (ExitCode(..))
import System.FilePath
import System.IO.Error (ioeGetErrorString)
import System.IO.Temp (withSystemTempDirectory)
import System.Process (readProcessWithExitCode)
import Test.Hspec
import Text.HTML.TagSoup (Tag(..), parseTags, fromAttrib)
import Text.Regex.TDFA ((=~), getAllTextMatches)

require :: Bool -> String -> IO ()
require ok message = unless ok (fail message)

routes :: [FilePath]
routes = ["user/README.md", "developer/README.md", "developer/architecture/README.md", "agents.md"]

render :: T.Text -> IO [Tag T.Text]
render markdown = do
  (status, html, err) <- readProcessWithExitCode "cmark-gfm" ["--unsafe", "-e", "table"] (T.unpack markdown)
  require (status == ExitSuccess) ("Markdown renderer: " ++ err)
  pure (parseTags (T.pack html))

destinations :: [Tag T.Text] -> [T.Text]
destinations tags = [fromAttrib attribute tag | tag@(TagOpen name _) <- tags,
                     (element, attribute) <- [("a","href"),("img","src")], name == element]

checkRoutes :: FilePath -> IO ()
checkRoutes root = do
  let docs = root </> "docs"
  urls <- destinations <$> (render =<< Text.readFile (docs </> "README.md"))
  let paths = [T.takeWhile (`notElem` ("?#" :: String)) url | url <- urls,
               not ("//" `T.isPrefixOf` url), not (T.unpack url =~ ("^[a-zA-Z][a-zA-Z0-9+.-]*:" :: String))]
  actual <- mapM (canonicalizePath . (docs </>) . T.unpack . UTF8.decodeUtf8 . urlDecode False . UTF8.encodeUtf8) paths
  forM_ routes $ \route -> do
    target <- canonicalizePath (docs </> route)
    require (target `elem` actual) ("missing index route " ++ route)

checkLinks :: FilePath -> FilePath -> IO ()
checkLinks checker root = do
  (status, _, err) <- readProcessWithExitCode checker ["check-markdown",root] ""
  require (status == ExitSuccess) err

checkDiscovery :: FilePath -> IO ()
checkDiscovery root = do
  guide <- Text.readFile (root </> "docs/user/discovery.md")
  red <- Text.readFile (root </> "packages/hekate-server/examples/Red.hs")
  forM_ ["hekate-shared","hekate-client","hekate-server"] $ \pkg ->
    require (("`" <> pkg <> "`") `T.isInfixOf` guide) ("missing package " ++ T.unpack pkg)
  alias <- case [a | l <- T.lines red, ["import","qualified","Hekate.Server","as",a] <- [T.words l]] of
    [a] -> pure a
    _ -> fail "expected a qualified Hekate.Server import in Red.hs"
  forM_ ["publish","Return","serve"] $ \name -> do
    let op = alias <> "." <> name
        boundary t = maybe True (\(c,_) -> not (isAlphaNum c || c == '_')) (T.uncons t)
        mentioned = any (boundary . T.drop (T.length op + 1) . snd) (T.breakOnAll ("`" <> op) guide)
    require (op `T.isInfixOf` red && mentioned) ("missing Red operation " ++ T.unpack op)

checkMigration :: FilePath -> IO ()
checkMigration root = do
  page <- Text.readFile (root </> "docs/user/api.md")
  let rows = filter ("| `Hekate." `T.isPrefixOf`) (T.lines (snd (T.breakOn "## Migrating imports" page)))
  require (any ("Hekate.Shared.Response" `T.isInfixOf`) rows) "missing response migration row"
  forM_ rows $ \row -> case T.splitOn "|" row of
    ["",_,_,uses,examples,end] | T.null (T.strip end) -> do
      links <- destinations <$> render examples
      let paths = filter (".hs" `T.isSuffixOf`) links
          names = [name | piece <- drop 1 (T.splitOn "`Hekate." uses),
                   let (role, rest) = T.span ident piece, not (T.null role),
                   Just symbol <- [T.stripPrefix "." rest], let name = T.takeWhile ident symbol, not (T.null name)]
      require (not (null paths) && not (null names)) ("incomplete migration row " ++ T.unpack row)
      sources <- forM paths $ \path -> do
        file <- canonicalizePath (root </> "docs/user" </> T.unpack path)
        let relative = makeRelative root file
        require (isRelative relative && ".." `notElem` splitDirectories relative) ("example outside source: " ++ show path)
        Text.readFile file
      let identifiers = T.split (not . ident) (T.unlines sources)
      forM_ names $ \name -> require (name `elem` identifiers) ("missing example identifier " ++ T.unpack name)
    _ -> fail ("malformed migration row " ++ T.unpack row)
  where ident c = isAlphaNum c || c == '_'

filesUnder :: FilePath -> IO [FilePath]
filesUnder dir = do
  entries <- map (dir </>) . sort <$> listDirectory dir
  concat <$> forM entries (\path -> do
    link <- pathIsSymbolicLink path
    require (not link) ("unexpected symlink in source snapshot: " ++ path)
    directory <- doesDirectoryExist path
    if directory then filesUnder path else pure [path])

checkGuidePolicy :: FilePath -> IO ()
checkGuidePolicy root = do
  files <- filesUnder root
  let boundary = "(^|[^[:alnum:]_])"
      legacy = "\\./scripts/|source .*\\.hekate/env|hekate-0\\.1\\.0\\.0|`hekate`|" ++ boundary ++
               "(Hekate\\.Host([^[:alnum:]_]|$)|Host\\.[[:alnum:]_]+|import (qualified )?Hekate([[:space:]]|$)|blob/[0-9a-f]+/(triage|checks|src)/)"
      public = ["Hekate.Shape","Hekate.Shared","Hekate.Client","Hekate.Server"]
  forM_ files $ \path -> case (takeExtension path, splitDirectories (makeRelative root path)) of
    (".md",_) -> do
      current <- T.unpack . fst . T.breakOn "## Migrating imports" <$> Text.readFile path
      require (not (current =~ legacy)) ("obsolete guidance in " ++ path)
    (".hs",parts) | take 3 parts == ["examples","triage","app"] ||
                    take 1 parts == ["packages"] && take 1 (drop 2 parts) == ["examples"] -> do
      src <- readFile path
      let moduleChar c = isAlphaNum c || c `elem` ("_.'" :: String)
          imports = [m | line <- lines src, "import":rest <- [words line],
                     token:_ <- [dropWhile (=="qualified") rest],
                     let m = takeWhile moduleChar token, "Hekate" `isPrefixOf` m]
      forM_ imports $ \m -> require (m `elem` public) ("non-public example import " ++ m)
    _ -> pure ()

checkAgentEntries :: FilePath -> IO ()
checkAgentEntries root = do
  let clients = ["AGENTS.md", ".codex/agents/reviewer.toml", "CLAUDE.md", ".claude/agents/reviewer.md",
                 "GEMINI.md", ".gemini/commands/check.toml", ".github/copilot-instructions.md",
                 ".github/agents/reviewer.agent.md"]
      required = [".agents/HARNESS.md", "CONTRIBUTING.md", ".agents/agents/reviewer.md"]
      indexes = ["docs/README.md","docs/user/README.md","docs/developer/README.md",
                 "docs/developer/architecture/README.md","docs/agents.md",".agents/README.md"]
  missing <- filterM (fmap not . doesFileExist . (root </>)) (indexes ++ required)
  require (null missing) ("missing guide files " ++ show missing)
  forM_ clients $ \client -> do
    content <- readFile (root </> client)
    let extra = ["docs/agents.md" | client `elem` ["AGENTS.md","CLAUDE.md","GEMINI.md",".github/copilot-instructions.md"]]
        commands = getAllTextMatches (content =~ ("\\./tools/verify-release [[:alnum:]_-]+" :: String)) :: [String]
        actual = map (last . words) commands
        wanted = ["bootstrap","package","test","verify"]
        privatePattern = "/(home|Users|media|var/tmp)/|gh[pousr]_|github_pat_|PVT_|projects/[0-9]+|permissionMode|bypassPermissions" :: String
    forM_ (extra ++ required) $ \target ->
      require (T.pack target `T.isInfixOf` T.pack content) (client ++ " omits " ++ target)
    require (all (`elem` actual) wanted && all (`elem` wanted) actual) ("release commands in " ++ client)
    require (not (content =~ privatePattern)) ("nonportable agent entry " ++ client)

refuses :: String -> IOException -> Bool
refuses needle err = T.pack needle `T.isInfixOf` T.pack (ioeGetErrorString err)

main :: IO ()
main = do
  root <- getEnv "HEKATE_DOC_ROOT"
  checker <- getEnv "HEKATE_MARKDOWN_CHECKER"
  hspec $ do
    describe "GuideNavigation" $ do
      it "resolves source links and required index routes" $ checkLinks checker root >> checkRoutes root
      it "checks current guidance and the public example imports" $ checkGuidePolicy root
      it "recognizes public and internal modules before an attached import list" $
        withSystemTempDirectory "imports" $ \dir -> do
          let examples = dir </> "packages/hekate-shared/examples"
              source = examples </> "Example.hs"
          createDirectoryIfMissing True examples
          writeFile source "module Example where\nimport Hekate.Shared()\n"
          checkGuidePolicy dir
          writeFile source "module Example where\nimport Hekate.Shared.Internal()\n"
          checkGuidePolicy dir `shouldThrow` refuses "non-public example import Hekate.Shared.Internal"
      it "checks portable agent entries and release commands" $ checkAgentEntries root
      it "rejects obsolete names outside the historical migration table" $
        withSystemTempDirectory "legacy" $ \dir -> do
          let page = dir </> "Guide.md"
          writeFile page "## Migrating imports\nUse Host.exchange\n"
          checkGuidePolicy dir
          writeFile page "Use Host.exchange\n"
          checkGuidePolicy dir `shouldThrow` refuses "obsolete guidance"
      it "requires a rendered link to each route" $
        withSystemTempDirectory "routes" $ \dir -> do
          let docs = dir </> "docs"
              index = docs </> "README.md"
              links = unlines ["[guide](" ++ r ++ ")" | r <- routes]
          forM_ routes $ \r -> createDirectoryIfMissing True (takeDirectory (docs </> r)) >> writeFile (docs </> r) "# Guide\n"
          writeFile index links
          checkRoutes dir
          writeFile index ("\n```\n" ++ links ++ "```\n")
          checkRoutes dir `shouldThrow` refuses "missing index route"
      it "resolves setext headings and rejects fenced comments and broken destinations" $
        withSystemTempDirectory "guides" $ \dir -> do
          let page = dir </> "agents.md"
              index = dir </> "README.md"
              fence = "```bash\n# Details\n```\n"
          writeFile index "[Details](agents.md#details)"
          writeFile page fence
          checkLinks checker dir `shouldThrow` refuses "missing anchor"
          writeFile page (fence ++ "\n**Details**\n-------\n")
          checkLinks checker dir
          forM_ ["[API][ref]\n\n[ref]: missing.md", "![C4](missing.svg \"Context\")", "[Triage](triage/README.md)"] $ \bad -> do
            writeFile index bad
            checkLinks checker dir `shouldThrow` refuses "broken local link"
    describe "PublishedExamples" $ do
      it "matches discovery to the Red executable" $ checkDiscovery root
      it "checks each migration row against its linked examples" $ checkMigration root
      it "rejects a longer discovery name and a migration linked to the wrong symbol" $
        withSystemTempDirectory "published" $ \dir -> do
          let guides = dir </> "docs/user"
              examples = dir </> "packages/hekate-server/examples"
              guide = guides </> "discovery.md"
              source = examples </> "Red.hs"
              exampleLink = "[Red](../../packages/hekate-server/examples/Red.hs)"
              migration = "## Migrating imports\n| `Hekate.Host.Response` | pkg | `Hekate.Shared.Response` | " ++ exampleLink ++ " |\n"
          createDirectoryIfMissing True guides
          createDirectoryIfMissing True examples
          writeFile source "import qualified Hekate.Server as Red\nRed.publish Red.Return Red.serve Response\n"
          let discovery = "`hekate-shared` `hekate-client` `hekate-server` `Red.Return` `Red.serve` "
          writeFile guide (discovery ++ "`Red.publish`")
          checkDiscovery dir
          writeFile guide (discovery ++ "`Red.publisher`")
          checkDiscovery dir `shouldThrow` refuses "missing Red operation"
          writeFile (guides </> "api.md") migration
          checkMigration dir
          writeFile source "ResponseBody\n"
          checkMigration dir `shouldThrow` refuses "missing example identifier"
    describe "StandaloneArchive" $ it "checks each package with only its own files available" $
      withSystemTempDirectory "packages" $ \dir -> do
        let library = dir </> "hekate"
            demo = dir </> "triage"
        forM_ [library,demo] $ \pkg -> do
          createDirectory pkg
          writeFile (pkg </> "README.md") "# Guide"
          writeFile (pkg </> "TESTING.md") "[Guide](README.md#guide)"
          checkLinks checker pkg
        writeFile (library </> "TESTING.md") "[Guide](triage/README.md)"
        checkLinks checker library `shouldThrow` refuses "broken local link"
        writeFile (demo </> "TESTING.md") "[Guide](../hekate/README.md)"
        checkLinks checker demo `shouldThrow` refuses "outside root"
