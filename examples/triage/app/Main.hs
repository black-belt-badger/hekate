module Main where

import Control.Monad (unless, when)
import Data.Char (isSpace)
import Data.Aeson (Value, encode, object, toJSON, (.=))
import qualified Data.ByteString.Lazy as L
import qualified Data.Text.Encoding as UTF8
import qualified Data.Aeson.Key as Key
import Data.Text (Text)
import qualified Data.Text as T
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape (Portable, integer, portable)
import Queue
import Supervisor
import System.Environment (getArgs, lookupEnv)
import System.Exit (ExitCode(..), exitFailure)
import System.IO
import Text.Read (readMaybe)
import qualified TriagePeer
import qualified TriagePost
import Transport

quoted :: Text -> String
quoted = T.unpack . UTF8.decodeUtf8 . L.toStrict . encode

-- Unknown assignment terms cannot be accepted by supplying scripted "yes".
review :: Bool -> Intent -> Turn a -> IO Decision
review pinned intent turn = case selectedTool turn of
  Nothing -> decline "missing declaration"
  Just declared -> case reviewDeclaration declared of
    Left reason -> decline reason
    Right () -> promptClaim pinned intent declared (offeredChoice turn)
  where
    decline reason = do
      event $ object ["blocked" .= ("unexpected assignment terms" :: Text), "difference" .= reason,
                      "intent" .= intentJSON intent]
      inform ("Declined " ++ quoted (target intent) ++ " v" ++ show (integer (expected intent))
        ++ " " ++ quoted (subject intent) ++ " for " ++ quoted (worker intent) ++ " under " ++ quoted (reference intent)
        ++ ". Unexpected assignment terms at " ++ quoted reason ++ ".")
      pure Deny

promptClaim :: Bool -> Intent -> Declaration -> Choice -> IO Decision
promptClaim pinned intent declared choice = do
  let offer = proposal choice
      History _ _ scanned = preparationHistory declared
  event $ object ["review" .= intentJSON intent, "action" .= ("queue.claim" :: Text),
                  "prepared" .= map methodName scanned, "pinned" .= pinned, "round" .= generation choice,
                  "epoch" .= choiceEpoch choice, "tool" .= fmap offerName offer,
                  "description" .= (offer >>= offerDescription),
                  "fieldDescriptions" .= fieldDescriptions (advertised declared)]
  hPutStrLn stderr ("Review " ++ show (generation choice) ++ "   " ++ quoted (target intent)
    ++ " v" ++ show (integer (expected intent)) ++ "   " ++ quoted (subject intent))
  hPutStrLn stderr ("Assign to " ++ quoted (worker intent) ++ "   operation " ++ quoted (reference intent))
  mapM_ (hPutStrLn stderr . ("Queue says " ++) . quoted) (offer >>= offerDescription)
  mapM_ (\(name,desc) -> hPutStrLn stderr (quoted name ++ " " ++ quoted desc))
        (fieldDescriptions (advertised declared))
  let initial = if pinned then "Require assignment only." else "Use the reviewed declaration."
      prompt = if generation choice == 0 then initial else "The queue requested another review."
  hPutStr stderr (prompt ++ " Assign this ticket now? Type yes to approve, anything else to stop. ")
  hFlush stderr
  eof <- isEOF
  ok <- if eof then pure False else (=="yes") <$> getLine
  pure (if ok then Allow else Deny)

detailsJSON :: [(Text,Value)] -> Value
detailsJSON extra = object [Key.fromText k .= v | (k,v) <- extra]

finish :: Text -> [(Text,Value)] -> IO Bool
finish label extra = do
  let details = detailsJSON extra
  event $ object ["outcome" .= label, "details" .= details]
  inform (T.unpack label ++ "  " ++ T.unpack (UTF8.decodeUtf8 (L.toStrict (encode details))))
  when (label == "check-receipt") $
    inform "Run check KEY WORKER OPERATION REVISION TITLE using the original approval. Do not retry the write."
  pure (label `elem` ["claimed","verified","inspected"])

row :: Text -> TicketRow -> IO Bool
row label r = finish label [("row",rowJSON r)]

-- Existing rows carry no evidence of the original agreement or approval.
found :: TicketRow -> IO Bool
found r = finish "assignment-found" [("row",rowJSON r),("checked",toJSON ("identity-only" :: Text)),
                                      ("agreement",toJSON ("unknown" :: Text))]

failureDetails :: Cause -> Evidence -> [(Text,Value)]
failureDetails (SchemaConflict side path expectedValue actualValue) ev =
  [("reason",toJSON ("SchemaConflict" :: Text)),("evidence",toJSON (show ev)),
   ("side",toJSON (show side)),("path",toJSON path),
   ("expected",toJSON expectedValue),("actual",toJSON actualValue)]
failureDetails why ev = [("reason",toJSON (show why)),("evidence",toJSON (show ev))]

failure :: Text -> Cause -> Evidence -> IO Bool
failure label why ev = finish label (failureDetails why ev)

readResult :: Result TicketRow -> (Text,[(Text,Value)])
readResult (Answer r) = ("inspected",[("row",rowJSON r)])
readResult (PeerRefusal body) = ("unresolved",[("reason",toJSON (refusalReason body))])
readResult (Failure why ev) = ("unresolved",failureDetails why ev)

-- Keep both positions, including repeated keys. Completion order may differ.
keyed :: Text -> Result TicketRow -> Value
keyed key result =
  let (label,extra) = readResult result
  in object ["key" .= key, "outcome" .= label, "details" .= detailsJSON extra]

data Command = ShowOne Text | ShowPair Text Text | Check Text Text Text (Maybe (Portable, Text))
             | Claim Bool Text Text Text

parseCommand :: [Text] -> Maybe Command
parseCommand args = case args of
  ["show", key] -> Just (ShowOne key)
  ["show", left, right] -> Just (ShowPair left right)
  ["check", key, who, ref] -> Just (Check key who ref Nothing)
  ["check", key, who, ref, original, name]
    | Just n <- readMaybe (T.unpack original), n > 0, Right rev <- portable n ->
        Just (Check key who ref (Just (rev, name)))
  ["claim", key, who, ref] -> Just (Claim False key who ref)
  ["claim-pinned", key, who, ref] -> Just (Claim True key who ref)
  _ -> Nothing

run :: Binding -> Client s -> Command -> IO Bool
run binding client args = do
  end <- deadlineAfter 120000
  manager <- newSupervisor client
  let readOne step query = either (fail . T.unpack) (drive binding manager end LocalTerms step Nothing (const (pure Allow))) query
      showRead = uncurry finish . readResult
  case args of
    ShowPair left right -> do
      let readTicket key = readOne key (inspect key)
      (x,y) <- pair (readTicket left) (readTicket right)
      case (x,y) of
        (Answer one, Answer two) -> finish "inspected" [("rows",toJSON [rowJSON one,rowJSON two])]
        _ -> finish "unresolved" [("results",toJSON [keyed left x,keyed right y])]
    ShowOne key -> readOne "inspect" (inspect key) >>= showRead
    Check key who ref approval -> do
      answer <- readOne "receipt" (receipt key who ref approval)
      case (answer,approval) of
        (Answer r,Nothing) -> found r
        (Answer r,Just _) -> finish "verified" [("row",rowJSON r),("checked",toJSON ("approval" :: Text)),
                                               ("agreement",toJSON ("unknown" :: Text))]
        _ -> showRead answer
    Claim pinned key who ref -> do
      initial <- readOne "inspect" (inspect key)
      case initial of
        Answer r
          | matches key who ref r -> found r
          | not (T.null (assignee r)) -> row "already-assigned" r
          | Left why <- recoverable intent -> failure "not-issued" (Domain why) NotIssued
          | otherwise -> do
              query <- either (fail . T.unpack) pure (if pinned then pinnedClaim intent else claim intent)
              raw <- lookupEnv "TRIAGE_WORKER_MS"
              budget <- case raw of
                Nothing -> pure Nothing
                Just ms | Just n <- readMaybe ms, n > 0 && n <= 120000 -> pure (Just (1000*n))
                _ -> fail "invalid worker budget"
              result <- drive binding manager end RemoteTerms "claim" budget (review pinned intent) query
              case result of
                Answer stored -> row "claimed" stored
                PeerRefusal body -> finish "refused" [("reason",toJSON (refusalReason body))]
                Failure Declined ev -> failure "declined" Declined ev
                Failure why NotIssued -> failure "not-issued" why NotIssued
                Failure why ev -> failure "check-receipt" why ev
          where intent = Intent key (title r) (version r) who ref
        _ -> showRead initial

-- Match Python str.strip, including NEL and the information separators.
blankArgument :: String -> Bool
blankArgument = all (\c -> isSpace c || elem c ['\x1c'..'\x1f'] ||
                           elem c ['\x85','\x2028','\x2029'])

main :: IO ()
main = do
  hSetBuffering stdout LineBuffering
  args <- getArgs
  -- Keep the old optional --RTS prefix before DATE. Never strip command data.
  case dropWhile (== "--RTS") args of
    "peer":rest -> TriagePeer.runPeer rest
    ["post",port] -> TriagePost.runPost port False
    ["post",port,"delete"] -> TriagePost.runPost port True
    date:via:address:args' | not (any blankArgument args'), Just command <- parseCommand (map T.pack args') -> do
      rev <- case date of
        "2025-11-25" -> pure November2025
        "2026-07-28" -> pure July2026
        _ -> fail "unsupported date"
      binding <- case via of
        "stdio" -> pure Stdio
        "http" -> pure Http
        _ -> fail "expected stdio DB or http PORT"
      ((answer,final),status) <- withQueue rev binding address $ \link -> do
        (result,cleanup) <- withClient (standardSettings rev binding) link $ \client ->
          run binding client command
        settled <- awaitCleanup cleanup
        pure (result,settled)
      -- Report overall cleanup only after closing stdin and joining the peer.
      case status of
        ExitFailure code -> do
          event $ object ["cleanup" .= ("PeerFailed" :: Text), "endpoint" .= show final,
                          "peerExit" .= code]
          inform ("Queue peer exited " ++ show status)
          exitFailure
        ExitSuccess -> do
          event $ object ["cleanup" .= show final]
          case final of
            Clean -> unless answer exitFailure
            _ -> inform ("Endpoint cleanup reported " ++ show final) >> exitFailure
    _ -> fail "usage: triage DATE (stdio DB | http PORT) COMMAND"
