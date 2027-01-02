-- Run in the isolated archive consumer workspace with persistent external evidence.
module Compiler (run) where

import Case (runCase)
import Control.Monad (forM_, unless)
import System.Environment (getEnv)
import System.Exit (ExitCode (..), exitFailure, exitWith)
import System.FilePath ((</>))
import System.IO (IOMode (WriteMode), withBinaryFile)
import System.Process
  ( CreateProcess (std_err, std_out)
  , StdStream (UseHandle)
  , proc
  , rawSystem
  , waitForProcess
  , withCreateProcess
  )

run :: IO ()
run = do
  out <- getEnv "HEKATE_INSTALLED_OUT"
  ghcArgs <- lines <$> (getEnv "HEKATE_INSTALLED_GHC_ARGS" >>= readFile)
  let args = ghcArgs ++ ["-fno-code"]
  forM_ hiddenModules (checkHidden args out)
  runCase "public-neighbours" (checkPublicNeighbours args)
  forM_ rejectedCalls (checkRejected args out)

hiddenModules :: [String]
hiddenModules =
  ["Client.Engine", "Contract", "Client.Attempt", "Client.Stdio", "Server.Stdio", "Server.Engine"]

checkHidden :: [String] -> FilePath -> String -> IO ()
checkHidden args out suffix = runCase ("hidden/Hekate." ++ suffix) $ do
  let name = "Hekate." ++ suffix
      diag = out </> ("hidden-" ++ suffix ++ ".log")
  writeFile "Private.hs" (unlines ["module Private where", "import " ++ name])
  expectCompilerRejection args "Private.hs" diag
  rawSystem "grep" ["-Fq", "--", name, diag] >>= requireSuccess
  checkDiagnostic ["-q", "--", "hidden module"] diag
  putStrLn ("PASS hidden " ++ name)

checkPublicNeighbours :: [String] -> IO ()
checkPublicNeighbours args = do
  writeFile "Neighbours.hs" publicNeighbours
  rawSystem "ghc" (args ++ ["Neighbours.hs"]) >>= requireSuccess

publicNeighbours :: String
publicNeighbours = unlines
  [ "module Neighbours where"
  , "import Hekate.Client"
  , "import Hekate.Shared"
  , "import qualified Hekate.Server as S"
  , "import qualified Data.Text"
  , ""
  , "claim :: Interaction s Int -> IO (Snapshot Int)"
  , "claim = snapshot"
  , "run :: Work s -> IO Execution"
  , "run = execute"
  , "scoped :: Settings -> Connection -> Request Int -> IO (Either Cause (Watch Int),Cleanup)"
  , "scoped cfg link req = withClient cfg link (\\c -> withInteraction c 3000 req watch)"
  , "synchronous :: Definition () () -> IO (Either Data.Text.Text S.Service)"
  , "synchronous def = S.publish November2025 Stdio 0 def Nothing (\\() -> pure (S.Return ()))"
  ]

rejectedCalls :: [(String, String, [String])]
rejectedCalls =
  [ ( "worker as owner", "match.*type"
    , ["claim :: Work s -> IO (Snapshot Int)", "claim job = snapshot job"]
    )
  , ( "implicit continuation", "not in scope.*resume"
    , ["claim = resume"]
    )
  , ( "escaped interaction", "escape its scope|match type"
    , ["escape cfg link req = withClient cfg link (\\c -> withInteraction c 3000 req pure)"]
    )
  , ( "interactive response in synchronous handler", "match.*type"
    , [ "import Hekate.Shared"
      , "import qualified Hekate.Server as H"
      , "bad def = H.publish November2025 Stdio 0 def Nothing (\\() -> pure (H.AskAgain undefined))"
      ]
    )
  ]

checkRejected :: [String] -> FilePath -> (String, String, [String]) -> IO ()
checkRejected args out (name, reason, body) = runCase ("reject/" ++ name) $ do
  let diag = out </> ("reject-" ++ map dashSpace name ++ ".log")
      dashSpace ' ' = '-'
      dashSpace ch = ch
  writeFile "Invalid.hs" (unlines (["module Invalid where", "import Hekate.Client"] ++ body))
  expectCompilerRejection args "Invalid.hs" diag
  checkDiagnostic ["-Eiq", "--", reason] diag
  putStrLn ("PASS rejected " ++ name)

expectCompilerRejection :: [String] -> FilePath -> FilePath -> IO ()
expectCompilerRejection args source diag = do
  status <- withBinaryFile diag WriteMode $ \output ->
    withCreateProcess
      (proc "ghc" (args ++ [source])) {std_out = UseHandle output, std_err = UseHandle output}
      $ \_ _ _ child -> waitForProcess child
  case status of
    ExitFailure 1 -> pure ()
    ExitSuccess -> exitFailure
    failure -> exitWith failure

checkDiagnostic :: [String] -> FilePath -> IO ()
checkDiagnostic args diag = do
  status <- rawSystem "grep" (args ++ [diag])
  unless (status == ExitSuccess) $ do
    rawSystem "cat" ["--", diag] >>= requireSuccess
    exitWith status

requireSuccess :: ExitCode -> IO ()
requireSuccess ExitSuccess = pure ()
requireSuccess failure = exitWith failure
