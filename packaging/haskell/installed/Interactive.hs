-- Run in the isolated archive consumer workspace with persistent external evidence.
module Interactive (run) where

import Case (runCase)
import Control.Monad (forM_, unless)
import qualified Data.ByteString.Char8 as Bytes
import System.Directory (withCurrentDirectory)
import System.Environment (getEnv, getEnvironment, lookupEnv)
import System.Exit (ExitCode (..), exitWith)
import System.FilePath ((</>))
import System.IO (IOMode (WriteMode), hFlush, hPutStrLn, stderr, stdout, withBinaryFile)
import System.IO.Error (catchIOError, isDoesNotExistError, isPermissionError)
import System.Process
  ( CreateProcess (env, std_err, std_out)
  , StdStream (UseHandle)
  , proc
  , waitForProcess
  , withCreateProcess
  )

run :: IO ()
run = do
  out <- getEnv "HEKATE_INSTALLED_OUT"
  ghcArgs <- lines <$> (getEnv "HEKATE_INSTALLED_GHC_ARGS" >>= readFile)
  ownerPlan <- getEnv "HEKATE_INSTALLED_OWNER_RESULTS_PLAN"
  runCase "conversations" (conversations ghcArgs)
  runCase "readiness" (readiness out ghcArgs)
  runCase "cancel-metadata" (cancelMetadata out ghcArgs)
  runCase "booking" (booking out ghcArgs)
  runCase "owner-scope" (ownerScope out ghcArgs ownerPlan)

conversations :: [String] -> IO ()
conversations ghcArgs = do
  withCurrentDirectory "buyer-src" $
    checked (proc "ghc" (ghcArgs ++ ["Buyer.hs", "-o", "../buyer"]))
  withCurrentDirectory "seller-src" $
    checked (proc "ghc" (ghcArgs ++ ["Seller.hs", "-o", "../seller"]))
  checked (timed "45" "conversations" ["./buyer", "./seller"])

readiness :: FilePath -> [String] -> IO ()
readiness out ghcArgs = do
  hostRuns out ghcArgs "ReadyHost" "readiness" "readiness" 30 $ \workers _ ->
    forM_ ["5", "2"] $ \replyId ->
      faultCase (out </> ("duplicate-readiness-id-" ++ replyId ++ "-" ++ workers))
        ("DUPLICATE_ID", replyId) "60" "readiness" ["./duplicate-readiness-id", workers]
        Bytes.empty "duplicate readiness reply id"
  putStrLn "PASS regression readiness"

cancelMetadata :: FilePath -> [String] -> IO ()
cancelMetadata out ghcArgs = do
  hostRuns out ghcArgs "CancelHost" "cancel_metadata" "cancel-metadata" 36 $ \workers trace ->
    forM_ faults $ \(fault, rows, reason) -> do
      expected <- if rows == 0 then pure Bytes.empty else firstRows rows <$> Bytes.readFile trace
      faultCase (out </> ("cancel-" ++ fault ++ "-" ++ workers))
        ("CANCEL_FAULT", fault) "60" "cancel-metadata" ["./cancel-metadata-fault", workers]
        expected reason
  compareRuns out "cancel_metadata"
 where
  faults =
    [ ("fence", 0, "\"id\": expected 2, got 4")
    , ("duplicate", 0, "unexpected cancellation replies")
    , ("duplicate-envelope", 0, "duplicate cancel metadata reply jsonrpc")
    , ("duplicate-text", 0, "duplicate cancel metadata reply text")
    , ("escaped-text", 0, "duplicate cancel metadata reply text")
    , ("subscription", 32, "unexpected cancellation verdict (\"jul\",\"badSubscriptionBool\"")
    ]

booking :: FilePath -> [String] -> IO ()
booking out ghcArgs = do
  hostRuns out ghcArgs "Booking" "booking" "booking" 26 $ \workers _ ->
    forM_ faults $ \(fault, reason) ->
      faultCase (out </> ("booking-" ++ fault ++ "-" ++ workers))
        ("BOOKING_FAULT", fault) "60" "booking" ["./booking-fault", workers]
        Bytes.empty reason
  compareRuns out "booking"
 where
  faults =
    [ ("barrier", "\"id\": expected Number 2.0, got Number 9.0")
    , ("duplicate-text", "duplicate booking reply text")
    , ("held", "unexpected booking cleanup")
    , ("overflow", "unexpected booking cleanup")
    , ("hex-zero", "invalid booking diagnostics")
    ]

ownerScope :: FilePath -> [String] -> FilePath -> IO ()
ownerScope out ghcArgs ownerPlan = do
  let trace = out </> "owner.jsonl"
  compileHost ghcArgs "OwnerScope" "owner"
  traceCommand trace (timed "90" "owner-scope" ["./owner"])
  assertRows trace 32
  forM_ faults $ \(fault, reason) ->
    faultCase (out </> ("owner-" ++ fault))
      ("OWNER_FAULT", fault) "15" "owner-scope" ["./owner-fault"] Bytes.empty reason
  jobs <- maybe "2" id <$> lookupEnv "BUILD_JOBS"
  checked (proc "stack"
    [ "--stack-yaml", ownerPlan, "--system-ghc", "--no-install-ghc"
    , "--lock-file", "error-on-write", "-j" ++ jobs, "run", "hekate-owner-results", "--", trace
    ])
  printTrace "owner-scope" trace
  putStrLn "PASS regression owner scope 32"
 where
  faults =
    [ ("hello", "\"id\": expected")
    , ("marker", "missing owner booked marker")
    , ("cleanup", "unexpected owner cleanup")
    , ("reply", "unexpected owner exit or reply")
    , ("exit", "unexpected owner exit or reply")
    ]

hostRuns
  :: FilePath -> [String] -> String -> String -> String -> Int
  -> (String -> FilePath -> IO ()) -> IO ()
hostRuns out ghcArgs host probe driver rows controls = do
  compileHost ghcArgs host host
  forM_ ["1", "4"] $ \workers -> do
    let label = probe ++ "-" ++ workers
        trace = out </> (label ++ ".jsonl")
    traceCommand trace (timed "60" driver ["./" ++ host, workers])
    controls workers trace
    assertRows trace rows
    printTrace label trace

compareRuns :: FilePath -> String -> IO ()
compareRuns out probe = do
  checked (proc "cmp" [out </> (probe ++ "-1.jsonl"), out </> (probe ++ "-4.jsonl")])
  putStrLn ("PASS regression " ++ probe)

compileHost :: [String] -> String -> String -> IO ()
compileHost ghcArgs source executable =
  checked (proc "ghc"
    (ghcArgs ++ ["-rtsopts", "-outputdir", executable ++ "-obj", source ++ ".hs", "-o", executable]))

timed :: String -> String -> [String] -> CreateProcess
timed seconds driver arguments =
  proc "timeout" (seconds : ("./hekate-" ++ driver) : arguments)

traceCommand :: FilePath -> CreateProcess -> IO ()
traceCommand trace command =
  withBinaryFile trace WriteMode $ \output ->
    checked command {std_out = UseHandle output}

faultCase
  :: FilePath -> (String, String) -> String -> String -> [String]
  -> Bytes.ByteString -> String -> IO ()
faultCase logPath binding seconds driver arguments expected reason = do
  inherited <- getEnvironment
  let outputPath = logPath ++ ".out"
      errorPath = logPath ++ ".err"
      childEnv = binding : filter ((/= fst binding) . fst) inherited
      command = timed seconds driver arguments
  status <- withBinaryFile outputPath WriteMode $ \output ->
    withBinaryFile errorPath WriteMode $ \errors ->
      commandStatus command {env = Just childEnv, std_out = UseHandle output, std_err = UseHandle errors}
  case status of
    ExitFailure 1 -> pure ()
    ExitSuccess -> assertCase logPath "expected exit 1, got exit 0" False
    _ -> exitWith status
  diagnostics <- Bytes.readFile errorPath
  assertCase logPath ("missing diagnostic " ++ show reason) (Bytes.pack reason `Bytes.isInfixOf` diagnostics)
  actual <- Bytes.readFile outputPath
  assertCase logPath "unexpected stdout" (actual == expected)

firstRows :: Int -> Bytes.ByteString -> Bytes.ByteString
firstRows rows trace =
  case drop (rows - 1) (Bytes.elemIndices '\n' trace) of
    end : _ -> Bytes.take (end + 1) trace
    [] -> trace

assertRows :: FilePath -> Int -> IO ()
assertRows trace expected = do
  actual <- Bytes.count '\n' <$> Bytes.readFile trace
  assertCase trace ("expected " ++ show expected ++ " rows, got " ++ show actual) (actual == expected)

printTrace :: String -> FilePath -> IO ()
printTrace label trace = checked (proc "sed" ["s/^/" ++ label ++ " /", trace])

assertCase :: String -> String -> Bool -> IO ()
assertCase label message condition = unless condition $ do
  hPutStrLn stderr (label ++ ": " ++ message)
  exitWith (ExitFailure 1)

checked :: CreateProcess -> IO ()
checked command = do
  status <- commandStatus command
  unless (status == ExitSuccess) (exitWith status)

commandStatus :: CreateProcess -> IO ExitCode
commandStatus command = do
  hFlush stdout
  status <- catchIOError
    (withCreateProcess command $ \_ _ _ child -> waitForProcess child)
    handleLaunchError
  case status of
    -- System.Process reports a signal as a negative exit code on POSIX.
    ExitFailure signal | signal < 0 -> pure (ExitFailure (128 - signal))
    _ -> pure status
 where
  handleLaunchError err
    | isDoesNotExistError err = reportLaunchFailure err 127
    | isPermissionError err = reportLaunchFailure err 126
    | otherwise = ioError err

  reportLaunchFailure err code = do
    hPutStrLn stderr (show err)
    pure (ExitFailure code)
