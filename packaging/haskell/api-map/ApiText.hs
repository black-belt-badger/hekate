{-# LANGUAGE OverloadedStrings #-}
module ApiText (dequalify, normalize, migrate, inputNewlines, readInputText) where

import Data.Array ((!))
import Data.List (isPrefixOf)
import qualified Data.Text as T
import qualified Data.Text.IO as T
import Text.Regex.TDFA (Regex, makeRegex, matchAllText)

-- Match the universal newlines used for source files and compiler reports.
inputNewlines :: T.Text -> T.Text
inputNewlines = T.replace "\r" "\n" . T.replace "\r\n" "\n"

readInputText :: FilePath -> IO T.Text
readInputText path = inputNewlines <$> T.readFile path

substitute :: Regex -> (String -> String) -> T.Text -> T.Text
substitute regex replacement line = T.pack (go 0 input (matchAllText regex input))
  where
    input = T.unpack line
    go _ rest [] = rest
    go offset rest (m:ms) =
      let (token, (start, len)) = m ! 0
          (prefix, tokenAndRest) = splitAt (start - offset) rest
      in prefix ++ replacement token ++ go (start + len) (drop len tokenAndRest) ms

patternOf :: String -> Regex
patternOf = makeRegex

dequalify :: T.Text -> T.Text
dequalify = substitute (patternOf "([A-Z][[:alnum:]_]*\\.)+") (const "") . T.strip

normalize :: T.Text -> T.Text
normalize = localStrings . modules . T.replace "MCP.Attempt.deadlineAfter" "Hekate.Clock.deadlineAfter" . localUnits
  where
    unit = "(mcp-fourteen-0\\.0\\.14\\.14|hekate-(client|server|shared)-0\\.1\\.0\\.0)"
    localUnits = substitute (patternOf ("\\b" ++ unit ++ ":")) (const "")
    localStrings = substitute (patternOf ("\"" ++ unit ++ "(-inplace)?\"")) (const "\"local\"")
    -- Match a complete old module prefix, longest first, before mapping MCP alone.
    modules = substitute (patternOf "\\bMCP(\\.(Host|Client|Server|Attempt|Runtime|Stdio|Contract|Definition|Wire|Shape))?\\b") move
    move "MCP" = "Hekate.Client"
    move "MCP.Host" = "Hekate.Server"
    move "MCP.Client" = "Hekate.Client.Engine"
    move "MCP.Server" = "Hekate.Server.Engine"
    move "MCP.Attempt" = "Hekate.Client.Attempt"
    move "MCP.Runtime" = "Hekate.Client.Runtime"
    move "MCP.Stdio" = "Hekate.Client.Stdio"
    move name = "Hekate" ++ drop 3 name

migrate :: FilePath -> T.Text -> T.Text
migrate path = qualifiedHost . T.replace "import MCP.Shape" "import Hekate.Shape"
             . T.replace "import MCP\n" (T.unlines imports)
  where
    imports = ["import Hekate.Shared"] ++
      ["import Hekate.Client hiding (Settings(..))" | not ("examples/Seller" `isPrefixOf` path)]
    qualifiedHost input
      | path == "examples/Buyer.hs" = T.replace "H.stdio" "stdio" (T.replace "import qualified MCP.Host as H\n" "" input)
      | path == "checks/CleanupBoundary.hs" =
          let qualify token = case drop 2 token of
                "Frame" -> "Frame"
                "Response" -> "Response"
                name -> "C." ++ name
              moved = patternOf "\\bH\\.(Frame|Response|Incoming|Interactive|ControlPost|closeGraceUs|httpConnection)\\b"
          in substitute moved qualify (T.replace "import qualified MCP.Host as H"
               "import qualified Hekate.Server as H\nimport qualified Hekate.Client as C" input)
      | otherwise = T.replace "import qualified MCP.Host as H" "import qualified Hekate.Server as H" input
