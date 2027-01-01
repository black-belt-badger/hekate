{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Exception (bracket)
import Control.Monad (forM_, unless)
import Data.Aeson
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as B
import qualified Data.Text as T
import qualified Data.Text.IO as T
import qualified Database.SQLite3 as SQL
import System.Directory
import System.Environment (getArgs, getEnvironment)
import System.Exit (ExitCode(..), die)
import System.FilePath ((</>))
import System.IO (IOMode(WriteMode), withFile, hClose, hPutStr)
import System.Process

expect :: Bool -> String -> IO ()
expect ok message = unless ok (fail message)

block :: T.Text -> T.Text -> IO T.Text
block language document = case dropWhile (/= opening) (T.lines document) of
  _:rest | (body, _:after) <- break (== "```") rest, opening `notElem` after -> pure (T.unlines body)
  _ -> fail ("expected one complete " ++ T.unpack language ++ " block")
  where opening = "```" <> language

logged :: FilePath -> [(String,String)] -> FilePath -> [String] -> String -> IO ()
logged directory overrides logPath command input = do
  environment <- getEnvironment
  case command of
    program:args -> withFile logPath WriteMode $ \output ->
      withCreateProcess (proc program args) { cwd = Just directory,
          env = Just (overrides ++ filter ((`notElem` map fst overrides) . fst) environment),
          std_in = CreatePipe, std_out = UseHandle output } $ \pipe _ _ child -> do
        h <- maybe (fail "missing child input") pure pipe
        hPutStr h input
        hClose h
        status <- waitForProcess child
        expect (status == ExitSuccess) (program ++ " failed: " ++ show status)
    [] -> fail "empty command"

dates :: [String]
dates = ["2025-11-25","2026-07-28"]

red :: FilePath -> FilePath -> FilePath -> IO ()
red work external out = do
  front <- fst . T.breakOn "## First call through Triage" <$> T.readFile "README.md"
  guide <- T.readFile (work </> "client/hekate-client/README.md")
  forM_ [("haskell","Call.hs"),("bash","install.sh")] $ \(language,name) -> do
    source <- block language front
    packaged <- block language guide
    expect (source == packaged) ("guide divergence in " ++ name)
    T.writeFile (external </> name) source
  let logPath = out </> "quick-start.log"
  logged external [("HEKATE_CLIENT",work </> "client"),("HEKATE_SERVER",work </> "server")]
         logPath ["bash","-x","install.sh"] ""
  output <- lines <$> readFile logPath
  forM_ dates $ \date -> forM_
    ["(\"" ++ date ++ "\",[\"#ff0000\"],ExitSuccess)",
     "PASS " ++ date ++ " red twice, tool refusal, -32602, red again, clean EOF"] $ \line ->
      expect (length (filter (== line) output) == 1) ("missing or repeated " ++ line)

title :: T.Text
title = "Review the Łódź timetable"

row :: T.Text -> T.Text -> Int -> T.Text -> T.Text -> Value
row ticket label version worker operation = object
  ["ticket" .= ticket,"title" .= label,"version" .= version,"assignee" .= worker,"operation" .= operation]

outcome :: T.Text -> Value -> Value
outcome name details = object ["outcome" .= name,"details" .= details]

clean :: Value
clean = object ["cleanup" .= String "Clean"]

readLog :: FromJSON a => FilePath -> IO [a]
readLog path = B.readFile path >>= mapM (either fail pure . eitherDecodeStrict') . B.lines

checkEvents :: [Object] -> IO ()
checkEvents events = do
  let first = row "T-7" title 1 "" ""
      second = row "T-8" "Verify platform changes" 1 "" ""
      assigned = row "T-7" title 2 "Ada" "dispatch-7"
      select k = [Object o | o <- events, K.member k o]
      intent = object ["ticket" .= String "T-7","title" .= title,"expected" .= Number 1,
                       "worker" .= String "Ada","operation" .= String "dispatch-7"]
      prompts = [(K.lookup "round" o,K.lookup "pinned" o,K.lookup "review" o) | Object o <- select "review"]
  expect (select "outcome" ==
    [outcome "inspected" (object ["rows" .= [first,second]]),outcome "claimed" (object ["row" .= assigned]),
     outcome "verified" (object ["row" .= assigned,"checked" .= String "approval","agreement" .= String "unknown"])])
    "unexpected Triage outcomes"
  expect (prompts == [(Just (Number n),Just (Bool True),Just intent) | n <- [0,1]]) "unexpected Triage reviews"
  expect (select "cleanup" == replicate 3 clean) "unclean Triage walkthrough"

checkDatabase :: FilePath -> IO ()
checkDatabase path =
  bracket (SQL.open2 (T.pack path) [SQL.SQLOpenReadOnly] SQL.SQLVFSDefault) SQL.close $ \db -> do
    SQL.withStatement db "SELECT * FROM jobs LIMIT 0" $ \schema -> do
      width <- SQL.columnCount schema
      expect (width == 5) "unexpected stored receipt columns"
    SQL.withStatement db "SELECT ticket,title,version,assignee,operation FROM jobs ORDER BY ticket" $ \stmt -> do
      let check fields = do
            result <- SQL.step stmt
            expect (result == SQL.Row) "missing stored row"
            values <- SQL.columns stmt
            expect (values == fields) "incorrect stored receipt"
      check [SQL.SQLText "T-7",SQL.SQLText title,SQL.SQLInteger 2,SQL.SQLText "Ada",SQL.SQLText "dispatch-7"]
      check [SQL.SQLText "T-8",SQL.SQLText "Verify platform changes",SQL.SQLInteger 1,SQL.SQLNull,SQL.SQLNull]
      end <- SQL.step stmt
      expect (end == SQL.Done) "unexpected stored rows"

triage :: FilePath -> FilePath -> FilePath -> IO ()
triage work external out = do
  let runtime = work </> "triage/triage"
      db = work </> "demo.db"
      smoke = work </> "read.db"
      trace = out </> "try.log"
  doc <- T.readFile (runtime </> "README.md")
  after <- maybe (fail "missing Try it heading") pure
    (T.stripPrefix "## Try it\n" (snd (T.breakOn "## Try it\n" doc)))
  script <- block "bash" (fst (T.breakOn "\n## " after))
  let demo = external </> "try.sh"
  T.writeFile demo script
  logged runtime [("TRIAGE_DEMO_DB",db)] trace ["timeout","90","bash",demo] "yes\nyes\n"
  readLog trace >>= checkEvents
  checkDatabase db
  exe <- T.unpack . T.strip . T.pack <$> readCreateProcess
    (proc "cabal" ["list-bin","--offline","-v0","exe:triage"]) {cwd = Just runtime} ""
  copyFile db smoke
  bracket (SQL.open (T.pack smoke)) SQL.close $ \conn ->
    SQL.exec conn "DELETE FROM offers; DELETE FROM jobs WHERE ticket <> 'T-7'; UPDATE jobs SET version=1,assignee=NULL,operation=NULL"
  forM_ dates $ \date -> do
    let path = out </> ("stdio-" ++ date ++ ".jsonl")
    logged runtime [] path ["timeout","20",exe,date,"stdio",smoke,"show","T-7"] ""
    events <- readLog path
    expect (take 2 (reverse events) == [clean,outcome "inspected" (object ["row" .= row "T-7" title 1 "" ""])])
           ("incorrect independent read for " ++ date)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [workPath,outPath] -> do
      work <- canonicalizePath workPath
      out <- canonicalizePath outPath
      let external = work </> "quick-start"
      createDirectory external
      red work external out
      triage work external out
      putStrLn "PASS both red profiles, packaged wrapper, reviewed assignment, receipt and independent reads"
    _ -> die "usage: hekate-quickstart WORK EVIDENCE"
