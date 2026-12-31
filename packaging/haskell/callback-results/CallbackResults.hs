module Main (main) where

import Control.Monad (foldM, forM_, unless)
import Data.List (isInfixOf, isPrefixOf, tails, unsnoc)
import qualified Data.Map.Strict as Map
import System.Environment (getArgs)
import System.Exit (die)

type Site = (String, String, String)
type Rows = Map.Map (Site, String) String

-- Decisions prints tuples. Keep the final three fields together so the
-- eager/deferred comparison includes the complete, ordered event list.
insertRow :: Rows -> (Int, String) -> Either String Rows
insertRow rows (lineNumber, line) = case line of
  '(' : rest | Just (body, ')') <- unsnoc rest -> do
    (date, afterDate) <- field body
    (via, afterVia) <- field afterDate
    (site, afterSite) <- field afterVia
    (mode, detail) <- field afterSite
    let key = ((date, via, site), mode)
    unless (Map.notMember key rows) (Left ("duplicate callback row " ++ show key))
    pure (Map.insert key detail rows)
  _ -> malformed
  where
    malformed = Left ("invalid Decisions row at line " ++ show lineNumber)
    field input = case break (== ',') input of
      (value, ',' : rest) -> Right (value, rest)
      _ -> malformed

checkResults :: String -> Either String ()
checkResults input = do
  rows <- foldM insertRow Map.empty (zip [1..] (lines input))
  let sites = [(date, via, site) | date <- ["November2025", "July2026"],
               via <- ["Stdio", "Http"], site <- ["BeforeSend", "AcceptedInput",
               "AfterTurn", "AfterDecline", "Release"], via == "Http" || site /= "Release"]
  forM_ sites $ \key@(_, _, site) -> do
    let detail mode = maybe (Left ("missing callback row " ++ show (key, mode))) Right
                            (Map.lookup (key, mode) rows)
    success <- detail "Success"
    eager <- detail "Eager"
    deferred <- detail "Deferred"
    unless (eager == deferred) (Left ("eager/deferred mismatch " ++ show key))
    unless (failureMatches site eager) (Left ("unexpected callback failure " ++ show key))
    let verdict = if site == "AfterDecline" then "Declined" else "success"
    unless ((show verdict ++ ",\"Clean\"") `isPrefixOf` success)
      (Left ("unexpected callback success " ++ show key))
  unless (Map.size rows == 3 * length sites) (Left "unexpected callback rows")

failureMatches :: String -> String -> Bool
failureMatches site detail = case site of
  "BeforeSend" -> detail == raised ++ ",[\"decide\",\"checked\"]"
  "AcceptedInput" -> "PeerError (-32603)" `isInfixOf` detail && absent "\"delivered\""
  "AfterTurn" -> raised `isPrefixOf` detail && length (filter (isPrefixOf "\"decide\"") (tails detail)) == 1
  "AfterDecline" -> raised `isPrefixOf` detail && absent "\"sent\""
  "Release" -> "Quarantined ReleaseFailed Clean" `isInfixOf` detail
  _ -> False
  where
    raised = "\"raised\",\"closed\""
    absent token = not (token `isInfixOf` detail)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [path] -> readFile path >>= either die pure . checkResults
    _ -> die "usage: hekate-callback-results DECISIONS-LOG"
