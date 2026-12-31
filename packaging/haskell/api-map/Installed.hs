module Installed (Project(..), importProject, installedProject, flags, capture, checked, require) where

import ApiText (inputNewlines)
import Control.Monad (unless)
import Data.Aeson (eitherDecodeFileStrict')
import qualified Data.Map.Strict as Map
import qualified Data.Text as T
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.Process (CreateProcess(..), proc, readCreateProcessWithExitCode)

data Project = Project
  { label :: String
  , database :: FilePath
  , packages :: [String]
  }

importProject :: FilePath -> String -> Project
importProject work version = Project "import" (work </> "import" </> "packagedb" </> ("ghc-" ++ version)) ["mcp-fourteen"]

installedProject :: FilePath -> FilePath -> String -> String -> IO Project
installedProject work out version name = do
  roots <- eitherDecodeFileStrict' (out </> (name ++ "-roots.json"))
  paths <- either fail pure (roots :: Either String (Map.Map String FilePath))
  pure (Project name (work </> name </> "dist-newstyle" </> "packagedb" </> ("ghc-" ++ version)) (Map.keys paths))

flags :: FilePath -> Project -> [String]
flags store project = ["-package-db", store, "-package-db", database project]
                    ++ concatMap (\p -> ["-package", p]) (packages project)

require :: Bool -> String -> IO ()
require ok message = unless ok (fail message)

checked :: Maybe FilePath -> FilePath -> [String] -> String -> IO (T.Text, String)
checked dir exe args input = do
  (status, output, err) <- readCreateProcessWithExitCode (proc exe args){cwd = dir} input
  require (status == ExitSuccess) (unwords (exe:args) ++ ": " ++ show status ++ "\n" ++ err)
  pure (inputNewlines (T.pack output), err)

capture :: FilePath -> [String] -> IO T.Text
capture exe args = fst <$> checked Nothing exe args ""
