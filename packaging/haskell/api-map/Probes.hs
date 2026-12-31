{-# LANGUAGE OverloadedStrings #-}
module Probes (externalProbes) where

import Control.Monad (forM_, when)
import ApiText (migrate, readInputText)
import qualified Data.Text.IO as T
import Installed
import System.Directory (copyFile, createDirectory, listDirectory)
import System.Exit (ExitCode(..))
import System.FilePath ((</>), (<.>), takeFileName, takeExtension)
import System.IO (IOMode(WriteMode), withFile)
import System.Process (CreateProcess(..), StdStream(..), proc, waitForProcess, withCreateProcess)
import Text.Regex.TDFA (CompOption(caseSensitive), Regex, defaultCompOpt, defaultExecOpt, makeRegexOpts, matchTest)

compileProbe :: FilePath -> FilePath -> Project -> FilePath -> String -> Maybe String -> IO ()
compileProbe store out project folder mainName rejection = do
  let args = ["-XGHC2021","-threaded","-Wall","-Werror","-i","-i.","-hide-all-packages"] ++ flags store project
          ++ concatMap (\p -> ["-package",p]) ["base","text","aeson","bytestring","deepseq"]
          ++ [mainName <.> "hs"] ++ maybe ["-o","probe"] (const ["-fno-code"]) rejection
      logPath = out </> takeFileName folder <.> "log"
  status <- withFile logPath WriteMode $ \h ->
    withCreateProcess (proc "ghc" args){cwd=Just folder, std_out=UseHandle h, std_err=UseHandle h}
      (\_ _ _ child -> waitForProcess child)
  case rejection of
    Just reason -> do
      diagnostic <- readFile logPath
      let patternCI = makeRegexOpts defaultCompOpt{caseSensitive=False} defaultExecOpt reason :: Regex
      require (status == ExitFailure 1 && matchTest patternCI diagnostic) ("unexpected compiler result: " ++ logPath)
    Nothing -> do
      require (status == ExitSuccess) ("compilation failed: " ++ logPath)
      when (mainName == "Check") $ do
        _ <- checked (Just folder) "timeout" ["15","./probe"] ""
        pure ()

externalProbes :: FilePath -> FilePath -> FilePath -> FilePath -> Project -> Project -> (String -> IO Project) -> IO ()
externalProbes tag work store out original joint load = do
  client <- load "client"
  server <- load "server"
  shared <- load "shared"
  let fresh name = do
        let folder = work </> name
        createDirectory folder
        pure folder
      compile = compileProbe store out
      programs = [("Seller", server, ["examples/SellerPolicy.hs", "examples/Seller.hs"]),
                  ("Buyer", client, ["examples/Checkout.hs", "examples/Buyer.hs"]),
                  ("CleanupBoundary", joint, ["checks/CleanupBoundary.hs"])]
  forM_ programs $ \(mainName, role, files) ->
    forM_ [original, role] $ \project -> do
      folder <- fresh ("tag-" ++ label project ++ "-" ++ mainName)
      forM_ files $ \path -> do
        source <- readInputText (tag </> path)
        T.writeFile (folder </> takeFileName path) (if label project == "import" then source else migrate path source)
      compile project folder mainName Nothing
  forM_ [(client,"Buyer"), (server,"Seller")] $ \(project, mainName) -> do
    let name = label project
        examples = work </> name </> ("hekate-" ++ name) </> "examples"
    folder <- fresh ("purchase-" ++ name)
    files <- listDirectory examples
    forM_ (filter ((== ".hs") . takeExtension) files) $ \file -> copyFile (examples </> file) (folder </> file)
    compile project folder mainName Nothing
  relay <- fresh "purchase"
  forM_ [("buyer",client), ("seller",server)] $ \(name,project) ->
    copyFile (work </> ("purchase-" ++ label project) </> "probe") (relay </> name)
  withFile (out </> "purchase.log") WriteMode $ \h -> do
    let command = proc "timeout" ["45",work </> "hekate-conversations","./buyer","./seller"]
    status <- withCreateProcess command{cwd=Just relay,std_out=UseHandle h} (\_ _ _ child -> waitForProcess child)
    require (status == ExitSuccess) "installed purchase failed"
  forM_ [shared,joint] $ \project -> do
    folder <- fresh ("typed-" ++ label project)
    copyFile ("packaging" </> label project <.> "hs") (folder </> "Check.hs")
    compile project folder "Check" Nothing
  forM_ [(shared,["Hekate.Client","Hekate.Server"]),(client,["Hekate.Server"]),
         (server,["Hekate.Client"]),(joint,["Hekate","Hekate.Host"])] $ \(project, forbidden) ->
    forM_ forbidden $ \modName -> do
      folder <- fresh ("absent-" ++ label project ++ "-" ++ modName)
      writeFile (folder </> "Absent.hs") ("module Absent where\nimport " ++ modName ++ "\n")
      let literal '.' = "\\."
          literal c = [c]
      compile project folder "Absent" (Just ("Could not find module.*" ++ concatMap literal modName))
  forM_ ["Product","Display","VendorKey"] $ \name -> do
    folder <- fresh ("abstract-" ++ name)
    writeFile (folder </> "Invalid.hs") (unlines ["module Invalid where","import Hekate.Shared",
                                                  "import Hekate.Shared.Protocol","build = " ++ name])
    let reason = if name == "VendorKey" then "Illegal term-level use of the type constructor .*VendorKey"
                 else "non-bidirectional pattern synonym.*" ++ name
    compile shared folder "Invalid" (Just reason)
  putStrLn "PASS isolated tag migrations, role exclusions, typed exchange and independent purchase"
