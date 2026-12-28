{-# LANGUAGE DeriveAnyClass #-}
module Queue (TicketRow(..), Intent(..), recoverable, inspect, claim, pinnedClaim, receipt, rowJSON, intentJSON, matches, reviewDeclaration, refusalReason) where

import Control.DeepSeq (NFData)
import qualified Data.ByteString.Lazy as L
import Data.Aeson (encode, Value(Object), object, toJSON, (.=))
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KM
import Data.List (sort)
import Data.Text (Text)
import qualified Data.Text as T
import GHC.Generics (Generic)
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape

-- Keep these wire records independent of the Python service.
data TicketRow = TicketRow
  { ticket :: Text, title :: Text, version :: Portable, assignee :: Text, operation :: Text }
  deriving (Generic, NFData, Show)

data Intent = Intent
  { target :: Text, subject :: Text, expected :: Portable, worker :: Text, reference :: Text }
  deriving Generic

rowJSON :: TicketRow -> Value
rowJSON r = object ["ticket" .= ticket r, "title" .= title r, "version" .= integer (version r),
                    "assignee" .= assignee r, "operation" .= operation r]

intentJSON :: Intent -> Value
intentJSON i = object ["ticket" .= target i, "title" .= subject i, "expected" .= integer (expected i),
                       "worker" .= worker i, "operation" .= reference i]

-- Only name exact, known queue refusals. Never print arbitrary peer content
-- or turn a diagnostic into authority to retry a claim.
refusalReason :: Value -> Text
refusalReason (Object reply)
  | Just content <- KM.lookup "content" reply
  , [reason] <- [msg | msg <- known, content == oneText msg] = reason
  where
    oneText msg = toJSON [object ["type" .= ("text" :: Text), "text" .= msg]]
    known = ["No matching record", "Operation already used", "Ticket changed or already assigned",
             "This review is no longer available", "Assignment cannot be recovered by this queue"]
refusalReason _ = "Queue refused the request"

-- Leave 4 KiB for the result, dated envelope and loopback headers.
-- Measure the successor, including a possible extra revision digit.
recoverable :: Intent -> Either Text ()
recoverable i = do
  next <- portable (integer (expected i) + 1)
  let row = TicketRow (target i) (subject i) next (worker i) (reference i)
  if T.any (== '\0') (subject i) then Left "title cannot be supplied to check"
  else if L.length (encode (rowJSON row)) > 61440 then Left "assignment exceeds receipt budget"
  else Right ()

output :: Either Text (Record TicketRow)
output = record ["ticket","title","version","assignee","operation"]

checked :: TicketRow -> Either Text TicketRow
checked r
  | any (T.null . T.strip) [ticket r, title r] || integer (version r) < 1 = Left "invalid ticket"
  | T.null (assignee r) /= T.null (operation r) = Left "incomplete assignment"
  | not (T.null (assignee r)) && integer (version r) < 2 = Left "assignment before first revision"
  | otherwise = Right r

inspect :: Text -> Either Text (Request TicketRow)
inspect key = do
  out <- output
  def <- structured "queue.get" "Read ticket" (textField "ticket") out
  pure $ request def key $ \r ->
    if ticket r == key then checked r else Left "wrong ticket"

matches :: Text -> Text -> Text -> TicketRow -> Bool
matches key who ref r = ticket r == key && assignee r == who && operation r == ref

claimInput :: Either Text (Record Intent)
claimInput = record ["target","subject","expected","worker","reference"]

assignmentTerms :: Value
assignmentTerms = object ["scope" .= ("assignment-only" :: Text)]

-- This fixed queue trusts a small set of exact declarations. Erase only
-- explicitly accepted optional values, then compare the entire remaining
-- object, including both schemas. The library still binds the original JSON.
reviewDeclaration :: Declaration -> Either Text ()
reviewDeclaration declared = do
  ins <- claimInput
  out <- output
  let expectedTool = object ["name" .= ("queue.claim" :: Text),
                             "description" .= ("Claim the reviewed ticket" :: Text),
                             "inputSchema" .= schema ins, "outputSchema" .= schema out]
      allowedMeta = object ["org.example/assignment" .= assignmentTerms]
      clean = omit ["_meta"] [object [],allowedMeta]
            . omit ["annotations"] [object []]
            . omit ["inputSchema","properties","worker","description"]
                   [toJSON ("Name of the assignee" :: Text)]
      omit [key] allowed obj@(Object o) = case KM.lookup key o of
        Just value | value `elem` allowed -> Object (KM.delete key o)
        _ -> obj
      omit (key:rest) allowed obj@(Object o) = case KM.lookup key o of
        Just value -> Object (KM.insert key (omit rest allowed value) o)
        Nothing -> obj
      omit _ _ obj = obj
      -- Give the first differing JSON Pointer without echoing remote values.
      pointer (Just (Object got)) (Just (Object want)) =
        case [k | k <- sort (KM.keys (KM.union got want)), KM.lookup k got /= KM.lookup k want] of
          k:_ -> "/" <> escape (Key.toText k) <> pointer (KM.lookup k got) (KM.lookup k want)
          [] -> ""
      pointer _ _ = ""
      escape = T.replace "/" "~1" . T.replace "~" "~0"
      actual = clean (toolDeclaration declared)
  if actual == expectedTool then Right ()
    else Left (pointer (Just actual) (Just expectedTool))

claim :: Intent -> Either Text (Request TicketRow)
claim i = do
  fields <- claimInput
  out <- output
  def <- structured "queue.claim" "Assign only this revision" fields out
  pure $ request def i (validateApproval i)

-- Share the exact approval predicate between the write and a later read.
validateApproval :: Intent -> TicketRow -> Either Text TicketRow
validateApproval i r =
    if matches (target i) (worker i) (reference i) r && title r == subject i
       && integer (version r) == integer (expected i) + 1
    then checked r else Left "receipt does not match approval"

-- Optional bilateral policy. Refuse an unavailable agreement, never downgrade it.
pinnedClaim :: Intent -> Either Text (Request TicketRow)
pinnedClaim i = do
  key <- vendorKey "org.example/assignment"
  let proof = object ["operation" .= reference i]
  claim i >>= requiring key assignmentTerms proof

-- Reconciliation is a separate read. Never resubmit the write to learn its fate.
receipt :: Text -> Text -> Text -> Maybe (Portable,Text) -> Either Text (Request TicketRow)
receipt key who ref approval = do
  out <- output
  def <- structured "queue.receipt" "Read a committed claim" (textField "operation") out
  pure $ request def ref $ \r ->
    case approval of
      Just (rev,name) -> validateApproval (Intent key name rev who ref) r
      Nothing | matches key who ref r -> checked r
              | otherwise -> Left "different claim"
