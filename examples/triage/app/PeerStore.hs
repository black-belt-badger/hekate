{-# LANGUAGE LambdaCase #-}
module PeerStore
  ( withStore, addTicket, invoke, catalog, policy, blank, freshToken, idFits, encodeFrame ) where

import Control.Exception (bracket, onException, mask)
import Control.Monad (unless, when)
import Data.Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString as B
import qualified Data.ByteString.Builder as Builder
import qualified Data.Aeson.Encoding as Encoding
import qualified Data.ByteString.Base64.URL as URL
import qualified Data.ByteString.Lazy as L
import Data.Char (isSpace, ord)
import Data.Int (Int64)
import Data.List (sort)
import Data.Scientific (toBoundedInteger)
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as UTF8
import Data.Time.Clock.POSIX (getPOSIXTime)
import qualified Database.SQLite3 as SQL
import Numeric (showHex)
import System.IO (IOMode(ReadMode), withBinaryFile)

policy :: Key
policy = "org.example/assignment"

limit :: Int64
limit = 9007199254740991

blank :: Text -> Bool
blank = T.all (\c -> isSpace c || c `elem` ['\x1c'..'\x1f'] || c `elem` ['\x85','\x2028','\x2029'])

freshToken :: Int -> IO Text
freshToken bytes = withBinaryFile "/dev/urandom" ReadMode $ \h -> do
  raw <- B.hGet h bytes
  unless (B.length raw == bytes) (fail "incomplete OS random token")
  pure (UTF8.decodeUtf8 (URL.encodeUnpadded raw))

withStore :: FilePath -> (SQL.Database -> IO a) -> IO a
withStore path use = bracket (SQL.open (T.pack path)) SQL.close $ \db -> do
  SQL.exec db "PRAGMA busy_timeout=5000"
  SQL.exec db "CREATE TABLE IF NOT EXISTS jobs(ticket TEXT PRIMARY KEY,title TEXT NOT NULL,version INTEGER NOT NULL DEFAULT 1,assignee TEXT,operation TEXT UNIQUE,CHECK ((assignee IS NULL) = (operation IS NULL))); CREATE TABLE IF NOT EXISTS offers(token TEXT PRIMARY KEY,intent TEXT NOT NULL,expires REAL NOT NULL)"
  use db

query :: SQL.Database -> Text -> [SQL.SQLData] -> IO (Maybe [SQL.SQLData])
query db sql args = SQL.withStatement db sql $ \stmt -> do
  SQL.bind stmt args
  SQL.step stmt >>= \case
    SQL.Done -> pure Nothing
    SQL.Row -> Just <$> SQL.columns stmt

rowValue :: Text -> Text -> Int64 -> Text -> Text -> Value
rowValue ticket title version assignee operation = object
  ["ticket" .= ticket, "title" .= title, "version" .= version, "assignee" .= assignee, "operation" .= operation]

-- Preserve the short JSON escapes used by the queue's published byte budgets.
-- Consume escape pairs together so literal strings such as "\\u0008" survive.
shortEscapes :: L.ByteString -> L.ByteString
shortEscapes = Builder.toLazyByteString . scan . L.toStrict
  where
    scan bytes = Builder.byteString prefix <> case B.uncons suffix of
      Nothing -> mempty
      Just (_,rest)
        | Just more <- B.stripPrefix "u0008" rest -> Builder.string8 "\\b" <> scan more
        | Just more <- B.stripPrefix "u000c" rest -> Builder.string8 "\\f" <> scan more
        | otherwise -> Builder.word8 92 <> Builder.byteString (B.take 1 rest) <> scan (B.drop 1 rest)
      where (prefix,suffix) = B.break (== 92) bytes

encodeFrame :: Value -> L.ByteString
encodeFrame = shortEscapes . encode

compactSize :: Value -> Int64
compactSize = L.length . encodeFrame

readable :: Text -> Bool
readable key = not (T.any (== '\0') key) && L.length (encode key) <= 61440

idFits :: Value -> Bool
idFits v = compactSize v <= 2048

addTicket :: FilePath -> Text -> Text -> IO ()
addTicket path ticket title = do
  when (blank ticket || blank title) (fail "Ticket and title required")
  unless (readable ticket) (fail "Ticket exceeds lookup budget")
  when (compactSize (rowValue ticket title 1 "" "") > 61440) (fail "Ticket exceeds initial row budget")
  withStore path $ \db -> do
    _ <- query db "INSERT INTO jobs(ticket,title) VALUES(?,?)" (map SQL.SQLText [ticket,title])
    pure ()

tools :: [(Text, Text, [Key])]
tools = [("queue.get","Read a ticket",["ticket"]), ("queue.receipt","Look up a claim by operation",["operation"]),
         ("queue.claim","Claim the reviewed ticket",["target","subject","expected","worker","reference"])]

schema :: [Key] -> Value
schema keys = object ["type" .= String "object","required" .= map Key.toText keys,"additionalProperties" .= False,
                      "properties" .= object [k .= field k | k <- keys]]
  where field k | k `elem` ["version","expected"] = object ["type" .= String "integer","minimum" .= negate limit,"maximum" .= limit]
                | otherwise = object ["type" .= String "string"]

catalog :: Bool -> Bool -> Value
catalog july next = object $ ["tools" .= page] ++ ["nextCursor" .= String "actions" | not next]
  where
    allTools = [object (["name" .= name,"description" .= descr,"inputSchema" .= schema fields,
                         "outputSchema" .= schema ["ticket","title","version","assignee","operation"]] ++
                        ["_meta" .= object [policy .= object ["scope" .= String "assignment-only"]] | july && name=="queue.claim"])
               | (name,descr,fields) <- tools]
    page = if next then drop 1 allTools else take 1 allTools

refusal :: Text -> Value
refusal reason = object ["isError" .= True,"content" .= [object ["type" .= String "text","text" .= reason]]]

result :: Maybe [SQL.SQLData] -> IO Value
result Nothing = pure (refusal "No matching record")
result (Just [SQL.SQLText k,SQL.SQLText title,SQL.SQLInteger n,who,op]) = do
  let optional SQL.SQLNull = pure ""
      optional (SQL.SQLText s) = pure s
      optional _ = fail "invalid stored assignment"
  assignee <- optional who
  operation <- optional op
  let value = rowValue k title n assignee operation
      rowText = Encoding.pairs ("ticket" .= k <> "title" .= title <> "version" .= n <>
                                "assignee" .= assignee <> "operation" .= operation)
  let reply msg = object ["structuredContent" .= value,"content" .= [object ["type" .= String "text","text" .= msg]]]
      full = reply (UTF8.decodeUtf8 (L.toStrict (shortEscapes (Encoding.encodingToLazyByteString rowText))))
  pure $ if compactSize full > 61440 then reply ("Queue record in structuredContent." :: Text) else full
result _ = fail "invalid stored ticket"

byTicket :: SQL.Database -> Text -> IO (Maybe [SQL.SQLData])
byTicket db k = query db "SELECT ticket,title,version,assignee,operation FROM jobs WHERE ticket=?" [SQL.SQLText k]

transaction :: SQL.Database -> IO a -> IO a
transaction db action = mask $ \restore -> do
  SQL.exec db "BEGIN IMMEDIATE"
  (restore action <* SQL.exec db "COMMIT") `onException` SQL.exec db "ROLLBACK"

invoke :: SQL.Database -> Bool -> Text -> Object -> Maybe Text -> IO Value
invoke db july name args state = case [fields | (n,_,fields) <- tools, n==name] of
  [fields] | sort (K.keys args) /= sort fields -> pure (refusal ("Expected fields: " <> T.intercalate ", " (map Key.toText fields)))
           | problem:_ <- [message | k <- fields, Just message <- [invalid k]] -> pure (refusal problem)
           | otherwise -> dispatch
  _ -> fail "unknown tool"
  where
    str k = case K.lookup k args of Just (String t) -> t; _ -> ""
    expected = case K.lookup "expected" args of Just (Number n) -> toBoundedInteger n; _ -> Nothing
    invalid "expected" | Just n <- expected, n >= 1 && n <= limit = Nothing
                       | otherwise = Just "expected must be an integer from 1 to 9007199254740991"
    invalid key | blank (str key) = Just (Key.toText key <> " must be a nonblank string")
                | otherwise = Nothing
    dispatch = case name of
      "queue.get" -> byTicket db (str "ticket") >>= result
      "queue.receipt" -> query db "SELECT ticket,title,version,assignee,operation FROM jobs WHERE operation=?" [SQL.SQLText (str "operation")] >>= result
      _ | Just n <- expected -> assign db july args state (str "target") (str "subject") n (str "worker") (str "reference")
        | otherwise -> fail "missing expected revision"

-- Older queue processes compare this persisted JSON as text. Keep their key
-- order, separators, short control escapes and ASCII-only string encoding.
storedIntent :: Text -> Text -> Int64 -> Text -> Text -> Text
storedIntent ticket title revision worker reference = T.concat
  ["{\"expected\": ", T.pack (show revision), ", \"reference\": ", quoted reference,
   ", \"subject\": ", quoted title, ", \"target\": ", quoted ticket,
   ", \"worker\": ", quoted worker, "}"]
  where
    quoted = T.concatMap ascii . UTF8.decodeUtf8 . L.toStrict . shortEscapes . encode
    ascii c
      | n < 127 = T.singleton c
      | n <= 0xffff = escape n
      | otherwise = let (hi,lo) = (n - 0x10000) `divMod` 1024
                    in escape (0xd800 + hi) <> escape (0xdc00 + lo)
      where n = ord c
    escape n = "\\u" <> T.justifyRight 4 '0' (T.pack (showHex n ""))

assign :: SQL.Database -> Bool -> Object -> Maybe Text -> Text -> Text -> Int64 -> Text -> Text -> IO Value
assign db july args state k title n who op
  | not (readable k && readable op) || any (T.any (== '\0')) [title,who] || compactSize (rowValue k title (n+1) who op) > 61440 =
      pure (refusal "Assignment cannot be recovered by this queue")
  | otherwise = transaction db $ do
      row <- byTicket db k
      used <- query db "SELECT 1 FROM jobs WHERE operation=?" [SQL.SQLText op]
      if row /= Just [SQL.SQLText k,SQL.SQLText title,SQL.SQLInteger n,SQL.SQLNull,SQL.SQLNull] || n >= limit
        then pure (refusal "Ticket changed or already assigned")
        else if used /= Nothing then pure (refusal "Operation already used")
        else if july then review else commit
  where
    commit = do
      _ <- query db "UPDATE jobs SET version=version+1,assignee=?,operation=? WHERE ticket=? AND version=? AND assignee IS NULL"
                [SQL.SQLText who,SQL.SQLText op,SQL.SQLText k,SQL.SQLInteger n]
      changed <- SQL.changes db
      unless (changed==1) (fail "lost the write transaction")
      byTicket db k >>= result
    review = do
      now <- realToFrac <$> getPOSIXTime
      _ <- query db "DELETE FROM offers WHERE expires<=?" [SQL.SQLFloat now]
      case state of
        Nothing -> do
          token <- freshToken 20
          _ <- query db "INSERT INTO offers VALUES(?,?,?)"
                 [SQL.SQLText token,SQL.SQLText (storedIntent k title n who op),SQL.SQLFloat (now+120)]
          pure (object ["resultType" .= String "input_required","requestState" .= token])
        Just token -> do
          stored <- query db "SELECT intent FROM offers WHERE token=?" [SQL.SQLText token]
          case stored of
            Just [SQL.SQLText intent] | decodeStrict' (UTF8.encodeUtf8 intent) == Just (Object args) -> do
              _ <- query db "DELETE FROM offers WHERE token=?" [SQL.SQLText token]
              commit
            _ -> pure (refusal "This review is no longer available")
