-- | Behavioral cases for the installed consumer. The runner stages the
-- consumer sources and hekate-callback-results in the current directory and
-- the public and heap probes in its probes/ subdirectory.
--
-- HEKATE_INSTALLED_OUT is the absolute directory for persistent evidence.
-- HEKATE_INSTALLED_GHC_ARGS is the absolute path to a file containing the
-- installed-unit GHC arguments, one argument per line (including -threaded).
-- The runner obtains the package databases from the packaged joint project.
module Behavior (run) where

import Case (runCase)
import Control.Monad (forM_, unless)
import qualified Data.ByteString as Bytes
import System.Directory (withCurrentDirectory)
import System.Environment (getEnv)
import System.Exit (ExitCode (..), exitWith)
import System.FilePath ((</>))
import System.IO (IOMode (WriteMode), hFlush, hPutStrLn, stderr, stdout, withFile)
import System.Process
  ( CreateProcess (..)
  , StdStream (..)
  , proc
  , waitForProcess
  , withCreateProcess
  )

run :: IO ()
run = do
  out <- getEnv "HEKATE_INSTALLED_OUT"
  ghcArgs <- getEnv "HEKATE_INSTALLED_GHC_ARGS" >>= fmap lines . readFile
  runCase "decisions-and-overlap" (decisionAndOverlapCases out ghcArgs)
  runCase "public-boundaries" (boundaryCases out ghcArgs)
  withCurrentDirectory "probes" $ do
    runCase "operation-lifecycle" (lifecycleCases ghcArgs)
    runCase "callbacks-and-diagnostics" (callbackAndDiagnosticCases out ghcArgs)
    runCase "signed-heap-delta" signedHeapDeltaCase
    forM_ ["0", "1"] $ \opt -> do
      runCase ("history-O" ++ opt) (historyCases ghcArgs opt)
      runCase ("review-O" ++ opt) (reviewHeapCases ghcArgs opt)
      runCase ("worker-retention-O" ++ opt) (workerRetentionCases ghcArgs opt)
      runCase ("public-retention-O" ++ opt) (publicRetentionCases ghcArgs opt)

decisionAndOverlapCases :: FilePath -> [String] -> IO ()
decisionAndOverlapCases out ghcArgs = do
  decisions <- regressionMatrix out ghcArgs "60" "Decisions"
  command "./hekate-callback-results" [decisions]
  forM_ callbackFaults $ \(fault, edit, reason) -> do
    let fixture = out </> ("callback-" ++ fault ++ ".log")
        diagnostic = fixture ++ ".err"
    withFile fixture WriteMode $ \handle ->
      checked (proc "sed" [edit, decisions]) {std_out = UseHandle handle}
    status <- withFile diagnostic WriteMode $ \handle ->
      execute (proc "./hekate-callback-results" [fixture]) {std_err = UseHandle handle}
    case status of
      ExitFailure 1 -> command "grep" ["-Fq", reason, diagnostic]
      ExitSuccess -> assertionFailure ("callback fixture unexpectedly passed: " ++ fault)
      failure -> checkExit failure
  reportRegression "Decisions" decisions ""

  overlap <- regressionMatrix out ghcArgs "60" "Overlap"
  checkRows 16 overlap
  reportRegression "Overlap" overlap ""
  where
    callbackFaults =
      [ ("missing", "1d", "missing callback row")
      , ("duplicate", "1p", "duplicate callback row")
      , ( "outcome"
        , "s/BeforeSend,Success,\"success\"/BeforeSend,Success,\"raised\"/"
        , "unexpected callback success"
        )
      ]

boundaryCases :: FilePath -> [String] -> IO ()
boundaryCases out ghcArgs =
  forM_ cases $ \(name, rows) -> do
    baseline <- regressionMatrix out ghcArgs "35" name
    whenReplyScope name baseline
    checkRows rows baseline
    reportRegression name baseline (" " ++ show rows)
  where
    cases =
      [ ("Entity", 18)
      , ("Repair", 5)
      , ("ResponseBoundary", 26)
      , ("Head", 22)
      , ("ReplyScope", 23)
      , ("CleanupBoundary", 70)
      ]
    whenReplyScope "ReplyScope" baseline =
      command "grep" ["-Fxq", "(JoinLate,Complete,[1],[1,0],[77],Clean)", baseline]
    whenReplyScope _ _ = pure ()

regressionMatrix :: FilePath -> [String] -> String -> String -> IO FilePath
regressionMatrix out ghcArgs seconds name = do
  let baseline = out </> (name ++ "-0-1.log")
  forM_ ["0", "1"] $ \opt -> do
    let binary = name ++ "-" ++ opt
    compile ghcArgs ["-rtsopts", "-O" ++ opt] (binary ++ "-obj") [name ++ ".hs"] binary
    forM_ ["1", "4"] $ \cores -> do
      let trace = out </> (binary ++ "-" ++ cores ++ ".log")
      capture trace (timed seconds binary (rts cores))
      command "cmp" [baseline, trace]
  pure baseline

lifecycleCases :: [String] -> IO ()
lifecycleCases ghcArgs = do
  compile ghcArgs [] "tests" ["OperationLifecycle.hs"] "tests-bin"
  checked (timed "35" "tests-bin" (rts "2"))
  forM_ ["ApprovalBinding", "Handoff", "OwnerHandoff", "WorkRetention", "Once"] $ \name -> do
    let binary = name ++ "-bin"
    compile ghcArgs [] (name ++ "-obj") [name ++ ".hs"] binary
    checked (timed "35" binary (rts "2"))

callbackAndDiagnosticCases :: FilePath -> [String] -> IO ()
callbackAndDiagnosticCases out ghcArgs =
  forM_ ["Callbacks", "Diagnostics"] $ \name -> do
    let binary = name ++ "-bin"
        evidence cores = out </> (name ++ "-" ++ cores ++ ".log")
    compile ghcArgs [] (name ++ "-obj") [name ++ ".hs"] binary
    forM_ ["1", "4"] $ \cores ->
      capture (evidence cores) (timed "60" binary (rts cores))
    command "cmp" [evidence "1", evidence "4"]
    reportRegression name (evidence "1") ""

signedHeapDeltaCase :: IO ()
signedHeapDeltaCase =
  command "ghc"
    [ "-v0", "-XGHC2021", "-Wall", "-Werror", "HeapDelta.hs", "-e"
    , "if map (liveDelta 10) [9, 10, 11] == [-1, 0, 1] then putStrLn \"PASS signed heap deltas\" else fail \"invalid heap delta\""
    ]

historyCases :: [String] -> String -> IO ()
historyCases ghcArgs opt = do
  compile ghcArgs (heapFlags opt) ("history" ++ opt) ["HistoryHeap.hs"] "histories"
  forM_ rows $ \args -> heapObservation ("history-" ++ opt) "histories" args
  pass ("PASS regression detached schema histories -O" ++ opt)
  where
    rows =
      [ [revision, transport, kind, storage]
      | revision <- ["July", "November"]
      , transport <- transports
      , kind <- ["schema", "path"]
      , storage <- storageModes
      ]

reviewHeapCases :: [String] -> String -> IO ()
reviewHeapCases ghcArgs opt = do
  compile ghcArgs (heapFlags opt) ("summary" ++ opt) ["ReviewHeap.hs"] "summaries"
  compile ghcArgs (heapFlags opt ++ ["-main-is", "ChildHeap"]) ("child" ++ opt)
    ["ChildHeap.hs", "ReviewHeap.hs"] "children"
  forM_ inputs $ \(transport, source, storage) -> do
    forM_ offers $ \(revision, kind) ->
      heapObservation ("offer-" ++ opt) "summaries" [revision, transport, kind, source, storage]
    forM_ ["remote", "local"] $ \mode ->
      heapObservation ("child-" ++ opt) "children" [mode, transport, source, storage]
  pass ("PASS regression detached successful reviews -O" ++ opt)
  where
    inputs = [(transport, source, storage) | transport <- transports, source <- ["tool", "field"], storage <- storageModes]
    offers = [(revision, kind) | revision <- ["November", "July"], kind <- ["choice", "declaration"]]

workerRetentionCases :: [String] -> String -> IO ()
workerRetentionCases ghcArgs opt = do
  compile ghcArgs (heapFlags opt) ("worker" ++ opt) ["WorkerHeap.hs"] "workers"
  forM_ ["lazy", "strict", "terminal", "choice", "watch", "snapshot", "history", "used"] $ \kind ->
    heapObservation ("worker-heap-" ++ opt) "workers" [kind]
  pass ("PASS worker retention -O" ++ opt)

publicRetentionCases :: [String] -> String -> IO ()
publicRetentionCases ghcArgs opt = do
  compile ghcArgs (heapFlags opt) ("heap" ++ opt) ["Retain.hs"] "retained"
  forM_ ["review", "followup", "epoch", "choice", "watch"] $ \kind ->
    checked (heapProcess "retained" [kind])
  pass ("PASS detached public values -O" ++ opt)

transports, storageModes :: [String]
transports = ["stdio", "HTTP"]
storageModes = ["copy", "slice"]

heapFlags :: String -> [String]
heapFlags opt = ["-O" ++ opt, "-rtsopts"]

heapProcess :: String -> [String] -> CreateProcess
heapProcess binary args = timed "25" binary (args ++ ["+RTS", "-T", "-N1"])

heapObservation :: String -> String -> [String] -> IO ()
heapObservation label binary args =
  withCreateProcess (heapProcess binary args) {std_out = CreatePipe} $ \_ output _ child ->
    case output of
      Just handle -> do
        formatter <- execute (proc "sed" ["s/^/" ++ label ++ " /"]) {std_in = UseHandle handle}
        producer <- waitForProcess child
        checkExit formatter
        checkExit producer
      Nothing -> assertionFailure ("missing stdout pipe for " ++ binary)

compile :: [String] -> [String] -> FilePath -> [FilePath] -> FilePath -> IO ()
compile ghcArgs flags objects sources binary =
  command "ghc" (ghcArgs ++ flags ++ ["-outputdir", objects] ++ sources ++ ["-o", binary])

rts :: String -> [String]
rts cores = ["+RTS", "-N" ++ cores]

timed :: String -> String -> [String] -> CreateProcess
timed seconds binary args = proc "timeout" (seconds : ("./" ++ binary) : args)

capture :: FilePath -> CreateProcess -> IO ()
capture evidence process =
  withFile evidence WriteMode $ \handle -> checked process {std_out = UseHandle handle}

checkRows :: Int -> FilePath -> IO ()
checkRows expected evidence = do
  rows <- Bytes.count 10 <$> Bytes.readFile evidence
  unless (rows == expected) $
    assertionFailure (evidence ++ ": expected " ++ show expected ++ " rows, got " ++ show rows)

reportRegression :: String -> FilePath -> String -> IO ()
reportRegression name baseline suffix = do
  command "sed" ["s/^/" ++ name ++ " /", baseline]
  pass ("PASS regression " ++ name ++ suffix)

pass :: String -> IO ()
pass message = putStrLn message >> hFlush stdout

assertionFailure :: String -> IO a
assertionFailure message = hPutStrLn stderr message >> exitWith (ExitFailure 1)

command :: FilePath -> [String] -> IO ()
command executable args = checked (proc executable args)

checked :: CreateProcess -> IO ()
checked process = execute process >>= checkExit

checkExit :: ExitCode -> IO ()
checkExit ExitSuccess = pure ()
checkExit (ExitFailure status)
  | status < 0 = exitWith (ExitFailure (128 - status))
  | otherwise = exitWith (ExitFailure status)

execute :: CreateProcess -> IO ExitCode
execute process = withCreateProcess process $ \_ _ _ child -> waitForProcess child
