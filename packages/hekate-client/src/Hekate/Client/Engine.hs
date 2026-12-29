{-# LANGUAGE OverloadedStrings, RankNTypes, RoleAnnotations #-}
module Hekate.Client.Engine
  ( Client, withClient, completion, Ticket, awaitCompletion, pollCompletion, Recovery(..), Cleanup(AcquisitionFailed,Clean,StopFailed,DisposalFailed,BothFailed,Pending,Quarantined), awaitCleanup, Connection, connection, fixture, Settings(..), Cause(..), Phase(..), Block(..), defaults, Binding(..), Frame(..), Response(..), Exchange
  , Incoming(..), ControlPost(..), Control(..), Release(..), BodyFailure(..), httpConnection, standardSettings, deadlineAfter
  , Context, newContext, rotate, probeContext
  , Evidence(..), Receipt(..), History(..), Purpose(..), effectEvidence
  , Selection(..), selectTool, boundProduct, boundDisplay
  , Run, newRun, history, sessionError, invoke, invokeContent, Once(..), Round(..), Outcome(..), Next, Offer(..), offer, resume, continueStep, decline
  , stepAuthority, claimStep, releaseStep, sealStep, pinStep, prepareDisplay, peekNext, Step, prepareStep, prepareContent, prepareChecked, perform, claimNext, withNext, nextStep, abandonStep, refuseStep, stepObserver, stepEpoch, nextObserver, generationOf, Requirement(..), VendorKey, vendorKey
  , finish, Call, Observer, prepareCall, execute, observer, callHistory, pollResult, callOnce, inUse
  ) where


import Control.Concurrent.MVar
import Control.DeepSeq (NFData(..),force)
import Control.Exception (evaluate,mask,mask_,onException,finally)
import Data.Bifunctor (first)
import qualified Data.Text as T
import Data.Aeson (Value(..),toJSON,object,(.=))
import qualified Data.Aeson.KeyMap as KM
import Data.IORef
import qualified Data.Aeson.Key as K
import Data.Maybe (listToMaybe, mapMaybe)
import Data.Scientific (Scientific)
import Data.List (nub,sort)
import Data.Text (Text)
import Hekate.Client.Attempt
import Hekate.Shape
import Hekate.Shared
import Hekate.Client.Runtime (Evidence(..))
import Hekate.Shared.Protocol hiding (matches)

type role Run nominal
newtype Run s = Run Operation
newRun :: Client s -> IO (Run s)
newRun client = Run <$> begin client
history :: Run s -> IO History
history (Run op) = current op
sessionError :: Run s -> IO (Maybe Value)
sessionError (Run op) = originalError op

data Block = TextBlock Text deriving (Show,Eq)
instance NFData Block where rnf (TextBlock t) = t `seq` ()
data Outcome a = Accepted a Value | Refused Value | Failed Cause (Maybe Value)
  deriving (Show,Eq)
data Once a = Finished History (Outcome a) | NeedsInput History deriving (Eq,Show)
data Round s a = Done History (Outcome a) | Waiting History (Next s a)
type role Next nominal nominal
data Offer = Offer {offerName :: Text, offerDescription :: Maybe Text, offerRevision :: Maybe Text
                   , fieldDescriptions :: [(Text,Text)]}
  deriving (Show,Eq)
data Next s a = Next !Offer !(Step s a)
offer :: Next s a -> Offer
offer (Next summary _) = summary
data Decision s a = Stop (Outcome a) | Expired Int (Maybe Value) | Continue Int Int Value (Next s a)

effectEvidence :: History -> Evidence
effectEvidence (History _ _ rows)
  | any ((==PossiblyIssued) . evidence) effects = PossiblyIssued
  | any ((==Correlated) . evidence) effects = Correlated
  | otherwise = NotIssued
  where effects = filter (\r -> elem (purpose r) [Invoke,FollowUp]) rows

-- A pure observation never claims to revoke other references.
finish :: Round s a -> Once a
finish (Done h result) = Finished h result
finish (Waiting h _) = NeedsInput h

failure :: Cause -> Maybe Value -> IO (Decision s a)
failure why raw = pure (Stop (Failed why raw))

driveWith :: (Decision s a -> IO ()) -> Operation -> Phase -> Integer -> IO (Decision s a) -> IO (Round s a)
driveWith publish op expected end action = do
  let deny reason (Continue _ _ raw _) = Stop (Failed reason (Just raw))
      deny reason _ = Stop (Failed reason Nothing)
  result <- segment op expected end publish deny $ do
    d <- action
    let phase = case d of
          Expired _ _ -> Terminated SessionExpired
          Stop (Failed e _) -> Terminated e
          Stop _ -> Complete
          Continue n _ _ _ -> Awaiting n
        post = case d of
          Expired pinned _ -> Just $ do
            left <- remaining op
            if left < 2 then pure (RecoveryFailed Budget) else do
              recovered <- initialize op pinned end Recover
              pure $ case recovered of
                Good {} -> Recovered
                Bad e _ -> RecoveryFailed e
          _ -> Nothing
    let pin = case d of Continue _ epochNo _ _ -> Just epochNo; _ -> Nothing
    pure (phase,d,post,pin)
  h <- current op
  case result of
    Left e -> do
      case h of
        History _ (Terminated reason) _ | e==reason && e `notElem` [ClosedScope,ReconnectRequired,AlreadyUsed,Busy] ->
          publish (Stop (Failed e Nothing))
        _ -> pure ()
      pure (Done h (Failed e Nothing))
    Right (Expired _ raw) -> pure (Done h (Failed SessionExpired raw))
    Right (Stop value) -> pure (Done h value)
    Right (Continue _ _ _ next) -> pure (Waiting h next)

resume :: Next s a -> Bool -> IO (Round s a)
resume k@(Next _ (Step _ op _ _ _ _ _)) confirm = do
  valid <- guardIO (evaluate confirm)
  case valid of
    Left _ -> flip Done (Failed InvalidInput Nothing) <$> current op
    Right yes -> if yes then continueStep k else decline k

nextStep :: Next s a -> Step s a
nextStep (Next _ step) = step

nextObserver :: Next s a -> IO (Observer a)
nextObserver = stepObserver . nextStep

decline :: Next s a -> IO (Round s a)
decline (Next _ (Step _ op expected view _ _ end)) =
  case expected of
    Awaiting _ -> driveWith (publishDecision view) op expected end (failure Declined Nothing)
    _ -> flip Done (Failed AlreadyUsed Nothing) <$> current op

continueStep :: Next s a -> IO (Round s a)
continueStep (Next _ step@(Step _ _ _ _ _ run _)) = do
  answer <- run
  case answer of
    Waiting h _ -> maybe (Done h (Failed AlreadyUsed Nothing)) (Waiting h) <$> claimNext step
    done -> pure done

toolsCap :: Value -> Bool
toolsCap v = case field "capabilities" v >>= field "tools" of
  Just obj@(Object _) -> case field "listChanged" obj of
    Nothing -> True
    Just (Bool _) -> True
    _ -> False
  _ -> False

hasInfo :: Value -> Bool
hasInfo v = case (get "name" v,get "version" v) of
  (Just (_::Text),Just (_::Text)) -> True
  _ -> False

cache :: Value -> Maybe Scientific
cache page = do
  life <- get "ttlMs" page
  let scope = get "cacheScope" page :: Maybe Text
  if life >= 0 && elem scope [Just "private",Just "public"] then Just life else Nothing

-- Absence disables tasks. A malformed known node must not look absent.
taskCapability :: Value -> Maybe Bool
taskCapability = walk ["capabilities","tasks","requests","tools","call"]
  where
    walk [] (Object _) = Just True
    walk (k:ks) v@(Object _) = case field k v of
      Nothing -> Just False
      Just child -> walk ks child
    walk _ _ = Nothing

initialize :: Operation -> Int -> Integer -> Purpose -> IO Answer
initialize op pinned end why = mask $ \restore -> do
  let rev = profile (settings op)
      params = object ["protocolVersion" .= date rev,"capabilities" .= object [],"clientInfo" .= identity]
  (generation,_,prior) <- readIORef (session op)
  let mark sid phase = writeIORef (session op) (generation+1,sid,phase)
      abandon = do
        History _ _ rows <- current op
        if prior==Cold && why==Handshake && not (any ((==Handshake) . purpose) rows)
          then writeIORef (session op) (generation,Nothing,Cold)
          else mark Nothing Uncertain
      handshake = do
        hello <- restore (send op pinned end why "initialize" params [] Nothing)
        case hello of
          Good v hs _ | get "protocolVersion" v == Just (date rev) &&
                        toolsCap v, Just tasks <- taskCapability v, validInstructions v, Just info <- field "serverInfo" v, hasInfo info -> do
            let sid = header "Mcp-Session-Id" hs
            rememberSession op sid
            mark sid AwaitingReady
            ack <- restore (send op pinned end Ready "notifications/initialized" (object []) [] Nothing)
            case ack of
              Good {} -> mark sid (Active tasks)
              _ -> abandon
            pure ack
          Good v _ _ -> abandon >> pure (Bad BadDiscovery (Just v))
          e -> abandon >> pure e
  mark Nothing Negotiating
  handshake `onException` abandon

startProfile :: Operation -> Int -> Integer -> IO Answer
startProfile op pinned end = do
  (gen,_,phase) <- readIORef (session op)
  if profile (settings op) == November2025 then case phase of
    Active _ -> pure (Good Null [] 0)
    Cold -> initialize op pinned end Handshake
    _ -> writeIORef (session op) (gen,Nothing,Retired) >> pure (Bad ReconnectRequired Nothing)
  else do
    answer <- send op pinned end Discover "server/discover" (object []) [] Nothing
    case answer of
      Good v _ _ | Just vs <- get "supportedVersions" v, elem (date July2026) (vs :: [Text]),
                   toolsCap v, validInstructions v, Just _ <- cache v -> pure answer
      Good v _ _ -> pure (Bad BadDiscovery (Just v))
      _ -> pure answer

validInstructions :: Value -> Bool
validInstructions v = case field "instructions" v of
  Nothing -> True
  Just (String _) -> True
  _ -> False

-- Exact supported closed-product fragment. Compare without depending on key order.
compatible :: Record a -> Value -> Bool
compatible expected remote =
  let clean (Object o) = Object (KM.delete "description" (KM.delete "x-mcp-header" o))
      clean v = v
      rootKeys (Object o) = all (\k -> elem k ["type","required","properties","additionalProperties","description"]) (KM.keys o)
      rootKeys _ = False
      props v = case field "properties" v of
        Just (Object ps) -> Just (fmap clean ps)
        _ -> Nothing
  in rootKeys remote && field "type" remote == Just (String "object") &&
     field "additionalProperties" remote == Just (Bool False) &&
     fmap sort (get "required" remote) == Just (sort (fields expected)) &&
     props remote == props (schema expected)

-- The initial scan and every subsequent scan share the dated catalogue
-- resolver below. The private binding cannot be supplied by an application.
data Selection = Selection !Int !Int !Offer !Value
instance NFData Selection where
  rnf (Selection epochNo pairing (Offer key desc rev props) raw) =
    rnf (epochNo,pairing,key,desc,rev,props,raw)

data Policy a = Trusted | Inspect (Selection -> a) (Maybe Value) | Bound Selection

-- Diagnose exact-product mismatches only. Normalize the same annotations and
-- unordered required lists as compatible. Report the first divergent path.
explain :: SchemaSide -> Maybe Value -> Maybe Value -> Cause
explain side wanted got = case difference [] (norm <$> wanted) (norm <$> got) of
  Just causeAt -> causeAt
  Nothing -> SchemaMismatch
  where
    norm (Object o) = Object (KM.mapWithKey adjust (KM.delete "description" o))
    norm v = v
    adjust "properties" (Object ps) = Object (fmap strip ps)
    adjust "required" value = case get "required" (object ["required" .= value]) of
      Just xs -> toJSON (sort (xs :: [Text]))
      _ -> value
    adjust _ v = v
    strip (Object o) = Object (KM.delete "x-mcp-header" (KM.delete "description" o))
    strip v = v
    difference path a b | a == b = Nothing
                         | Just (Object x) <- a, Just (Object y) <- b =
                             let keys = sort (KM.keys (KM.union x y))
                                 descend k = difference (path ++ [K.toText k]) (KM.lookup k x) (KM.lookup k y)
                             in listToMaybe (mapMaybe descend keys)
                         | otherwise = Just (SchemaConflict side (map T.copy path)
                                               (detach <$> a) (detach <$> b))
    -- A short Text may be a slice of a much larger application buffer.
    -- Forcing a Value does not detach keys, required names or nested text.
    detach (String t) = String (T.copy t)
    detach (Array xs) = Array (fmap detach xs)
    detach (Object o) = Object (KM.fromList
      [(K.fromText (T.copy (K.toText k)), detach x) | (k,x) <- KM.toList o])
    detach v = v

selectTool :: Client s -> Integer -> Maybe Requirement -> Bool -> Text -> Record i ->
              Maybe (Record o) -> i -> IO (Either (Cause,History,Maybe Value) (Selection,History))
selectTool client end terms projecting key ins outs arg = do
  run@(Run op) <- newRun client
  version <- withEpoch (context (settings op)) pure
  pinReview op version
  let accepts out = case outs of
        Just productOut -> maybe False (compatible productOut) out
        Nothing -> projecting || out == Nothing
      mode = Inspect id (schema <$> outs)
  result <- conduct mode projecting ((version,) <$> terms) (const (pure ())) run end key ins accepts
              (const (Right ())) (\_ _ -> Left BadInteraction) arg
  case result of
    Done h (Accepted selected raw) -> do
      let Journal _ _ live quarantine = journal op
      poisonedAtExit <- readIORef quarantine
      open <- readMVar live
      currentEpoch <- withEpoch (context (settings op)) pure
      pure $ case () of
        _ | poisonedAtExit /= Nothing -> Left (ReconnectRequired,h,Just raw)
          | not open -> Left (ClosedScope,h,Just raw)
          | currentEpoch /= version -> Left (ContextChanged,h,Just raw)
          | otherwise -> Right (selected,h)
    Done h (Failed e raw) -> pure (Left (e,h,raw))
    _ -> do
      h <- current op
      pure (Left (BadInteraction,h,Nothing))

boundProduct :: NFData a => Selection -> Maybe Requirement -> Client s -> Integer -> Tool i o ->
                (o -> Either Text a) -> i -> IO (Step s a)
boundProduct selected@(Selection version _ _ _) required client end spec refine arg = do
  run@(Run op) <- newRun client
  owned op Fresh (Just version) end (\publish ->
    invokePolicy (Bound selected) ((version,) <$> required) publish run end spec refine arg)

boundDisplay :: NFData a => Selection -> Bool -> Maybe Requirement -> Client s -> Integer -> Text ->
                Record i -> i -> ([Text] -> Either Text a) -> IO (Step s a)
boundDisplay selected@(Selection version _ _ _) projecting required client end key inputs arg refine = do
  run@(Run op) <- newRun client
  let decode _ blocks' = first (Domain . short) (refine [t | TextBlock t <- blocks'])
  owned op Fresh (Just version) end (\publish ->
    conduct (Bound selected) projecting ((version,) <$> required) publish run end key inputs
      (\out -> projecting || out == Nothing) (const (Right ())) decode arg)

-- The caller owns a single-use effect and can retain the result independently
-- of the thread executing it. No result is fabricated on an early exception.
data Observer a = Observer !Int !(MVar Journal) !(MVar (Maybe (Outcome a)))
generationOf :: Observer a -> Int
generationOf (Observer n _ _) = n

observeRound :: Operation -> Int -> IO (Observer a)
observeRound op n = do
  trace <- newMVar $! journal op
  Observer n trace <$> newEmptyMVar

publishDecision :: Observer a -> Decision s a -> IO ()
publishDecision (Observer _ _ result) d = do
  _ <- tryPutMVar result $! case d of
    Stop value -> Just value
    Expired _ raw -> Just (Failed SessionExpired raw)
    Continue {} -> Nothing
  pure ()

-- The expected declaration and the selected request value are application data.
data Requirement = Requirement VendorKey Value Value
type role Step nominal nominal
data Step s a = Step !(Maybe Int) !Operation !Phase !(Observer a) !(MVar (Next s a))
                     (IO (Round s a)) !Integer

-- Force the projection before it crosses an IO boundary. Storing an unevaluated
-- selector would retain the whole executable action at -O0.
stepObserver :: Step s a -> IO (Observer a)
stepObserver (Step _ _ _ view _ _ _) = evaluate view
pinStep :: Step s a -> IO Int
pinStep (Step version op _ _ _ _ _) = do
  n <- maybe (withEpoch (context (settings op)) pure) pure version
  pinReview op n
  pure n
stepAuthority :: Step s a -> IO (Bool,Bool,Integer)
stepAuthority (Step _ op _ _ _ _ _) = reviewState op
claimStep :: Step s a -> Integer -> IO Bool
claimStep (Step _ op _ _ _ _ _) = claimReview op
releaseStep :: Step s a -> IO Bool
releaseStep (Step _ op _ _ _ _ _) = releaseReview op
sealStep :: Step s a -> IO ()
sealStep (Step _ op _ _ _ _ _) = sealReview op
stepEpoch :: Step s a -> Maybe Int
stepEpoch (Step version _ _ _ _ _ _) = version
perform :: Step s a -> IO (Once a)
perform (Step _ _ _ _ _ run _) = finish <$> run

-- The worker returns only an observation. A separate owner retrieves the
-- continuation once, even if the worker has already gone away.
claimNext :: Step s a -> IO (Maybe (Next s a))
claimNext (Step _ op _ view cell _ _) = mask_ $ do
  seen <- pollResult view
  case seen of
    Just (NeedsInput (History _ (Awaiting n) _)) | n==generationOf view+1 -> do
      History _ p _ <- current op
      if p==Awaiting n then tryTakeMVar cell else pure Nothing
    _ -> pure Nothing

withNext :: Step s a -> (Next s a -> IO b) -> IO (Maybe b)
withNext parent use = mask $ \restore -> do
  found <- claimNext parent
  case found of
    Nothing -> pure Nothing
    Just k -> (Just <$> restore (use k)) `finally` abandonOwned (nextStep k)
  where
    abandonOwned child = do
      _ <- abandonStep child
      pendingNext <- claimNext child
      maybe (pure ()) (abandonOwned . nextStep) pendingNext

abandonStep, refuseStep :: Step s a -> IO Bool
abandonStep = endLocal Abandoned
refuseStep = endLocal Declined

endLocal :: Cause -> Step s a -> IO Bool
endLocal reason (Step _ op expected view _ _ _) = mask_ $ do
  won <- abandonRound op expected reason
  if won then publishDecision view (Stop (Failed reason Nothing)) else pure ()
  pure won

owned :: Operation -> Phase -> Maybe Int -> Integer ->
         ((Decision s a -> IO ()) -> IO (Round s a)) -> IO (Step s a)
owned op expected epochNo end run = do
  let n = case expected of Awaiting i -> i; _ -> 0
  view <- observeRound op n
  cell <- newEmptyMVar
  let publish decision = do
        case decision of
          Continue _ _ _ k -> putMVar cell $! k
          _ -> pure ()
        publishDecision view decision
  pure $! Step epochNo op expected view cell (run publish) end

prepareStep :: NFData a => Client s -> Integer -> Tool i o -> (o -> Either Text a) -> i -> IO (Step s a)
prepareStep = planStep Nothing

prepareChecked :: NFData a => Requirement -> Client s -> Integer -> Tool i o -> (o -> Either Text a) -> i -> IO (Step s a)
prepareChecked required = planStep (Just required)

planStep :: NFData a => Maybe Requirement -> Client s -> Integer -> Tool i o -> (o -> Either Text a) -> i -> IO (Step s a)
planStep required client end spec refine arg = do
  run@(Run op) <- newRun client
  pinned <- traverse (\request -> withEpoch (context (settings op)) (\epochNo -> pure (epochNo,request))) required
  owned op Fresh (fst <$> pinned) end (\publish -> invokeWith pinned publish run end spec refine arg)

prepareContent :: Client s -> Integer -> Text -> Record i -> i -> IO (Step s [Block])
prepareContent client end key inputs arg = do
  run@(Run op) <- newRun client
  owned op Fresh Nothing end (\publish -> contentWith publish run end key inputs arg)

data Call a = Call !(MVar (IO (Once a,Cleanup))) !(Observer a)

observer :: Call a -> Observer a
observer (Call _ view) = view

callHistory :: Observer a -> IO (Maybe History)
callHistory (Observer _ ref _) = tryReadMVar ref >>= traverse readJournal

pollResult :: Observer a -> IO (Maybe (Once a))
pollResult view@(Observer _ _ result) = do
  published <- tryReadMVar result
  case published of
    Nothing -> pure Nothing
    Just outcome -> do
      snapshot <- callHistory view
      pure (fmap (\h -> maybe (NeedsInput h) (Finished h) outcome) snapshot)

execute :: Call a -> IO (Once a,Cleanup)
execute (Call cell _) = mask $ \restore -> do
  claimed <- tryTakeMVar cell
  maybe (fail "call already claimed") restore claimed

prepareCall :: NFData a => Settings -> Connection -> Integer -> Tool i o -> (o -> Either Text a)
            -> i -> IO (Call a)
prepareCall cfg link end spec refine arg = do
  trace <- newEmptyMVar
  result <- newEmptyMVar
  let action = withClient cfg link $ \client -> mask $ \restore -> do
        run@(Run op) <- newRun client
        putMVar trace $! journal op
        roundValue <- restore (invokeWith Nothing (publishDecision (Observer 0 trace result)) run end spec refine arg)
        answer <- evaluate (finish roundValue)
        _ <- tryPutMVar result $! case answer of
          Finished _ value -> Just value
          NeedsInput _ -> Nothing
        pure answer
  cell <- newMVar action
  pure (Call cell (Observer 0 trace result))

callOnce :: NFData a => Settings -> Connection -> Integer -> Tool i o -> (o -> Either Text a)
         -> i -> IO (Once a,Cleanup)
callOnce cfg link end spec refine arg = prepareCall cfg link end spec refine arg >>= execute

invoke :: NFData a => Run s -> Integer -> Tool i o -> (o -> Either Text a) -> i -> IO (Round s a)
invoke = invokeWith Nothing (const (pure ()))

invokeWith :: NFData a => Maybe (Int,Requirement) -> (Decision s a -> IO ()) -> Run s -> Integer -> Tool i o
           -> (o -> Either Text a) -> i -> IO (Round s a)
invokeWith = invokePolicy Trusted

invokePolicy :: NFData a => Policy a -> Maybe (Int,Requirement) -> (Decision s a -> IO ()) -> Run s -> Integer ->
                Tool i o -> (o -> Either Text a) -> i -> IO (Round s a)
invokePolicy policy required publish run end spec refine =
  conduct policy False required publish run end (name spec) (input spec) (maybe False (compatible (output spec))) checkRefused decode
  where
    checkRefused v = case field "structuredContent" v of
      Nothing -> Right ()
      Just payload -> first (\(path,msg) -> OutputFailure ("structuredContent":map short path) (short msg))
                        (() <$ unpackAt Closed (output spec) payload)
    decode v _ = do
      payload <- maybe (Left (OutputFailure ["structuredContent"] "missing structured output")) Right (field "structuredContent" v)
      checked <- first (\(path,msg) -> OutputFailure ("structuredContent":map short path) (short msg))
                       (unpackAt Closed (output spec) payload)
      first (Domain . short) (refine checked)

-- A separate result type for tools that promise only display content.
invokeContent :: Run s -> Integer -> Text -> Record i -> i -> IO (Round s [Block])
invokeContent = contentWith (const (pure ()))

contentWith :: (Decision s [Block] -> IO ()) -> Run s -> Integer -> Text -> Record i -> i -> IO (Round s [Block])
contentWith publish run end key inputs = conduct Trusted False Nothing publish run end key inputs (== Nothing) (const (Right ())) decode
  where
    decode _ = Right

short :: Text -> Text
short = T.copy . T.take 160

validMetadata :: Value -> Bool
validMetadata v = maybe True isObject (field "_meta" v) && maybe True annotations (field "annotations" v)
  where
    isObject (Object _) = True
    isObject _ = False
    annotations a = isObject a && maybe True audience (field "audience" a) &&
      maybe True priority (field "priority" a) && maybe True timestamp (field "lastModified" a)
    audience (Array xs) = all (`elem` [String "user",String "assistant"]) xs
    audience _ = False
    priority (Number n) = n >= 0 && n <= 1
    priority _ = False
    timestamp (String _) = True
    timestamp _ = False

supported :: Value -> Bool
supported v = case compilePlan v of Left _ -> False; Right _ -> True

-- Text readers ignore structured payloads. Validate declarations independently
-- of mirror placement, including the values of the admitted schema keywords.
declared :: Value -> Bool
declared v@(Object o) = all valid (KM.toList o)
  where
    valid ("type",String t) = t `elem` ["object","array","string","integer","number","boolean","null"]
    valid ("properties",Object ps) = all declared (KM.elems ps)
    valid ("required",_) = case get "required" v :: Maybe [Text] of
      Just names -> nub names==names
      Nothing -> False
    valid ("description",String _) = True
    valid ("minimum",Number _) = True
    valid ("maximum",Number _) = True
    valid ("additionalProperties",Bool _) = True
    valid _ = False
declared _ = False

-- Admit only the unconstrained open form, up to harmless metadata and
-- spelling out defaults. Exact closed products still use compatible.
openEmpty :: Value -> Bool
openEmpty v@(Object o) =
  field "type" v == Just (String "object") &&
  all (\k -> k `elem` ["type","description","properties","required","additionalProperties"]) (KM.keys o) &&
  maybe True (==object []) (field "properties" v) &&
  maybe True (==toJSON ([]::[Text])) (field "required" v) &&
  maybe True (==Bool True) (field "additionalProperties" v)
openEmpty _ = False

blocks :: Value -> Either Cause [Block]
blocks v = do
  xs <- maybe (Left BadContent) Right (get "content" v)
  traverse block xs
  where
    block x = case field "type" x of
      Just (String "text") | not (validMetadata x) -> Left BadContent
      Just (String "text") -> maybe (Left BadContent) (Right . TextBlock) (get "text" x)
      Just (String _) -> Left UnsupportedBlock
      _ -> Left BadContent

conduct :: NFData a => Policy a -> Bool -> Maybe (Int,Requirement) -> (Decision s a -> IO ()) -> Run s -> Integer -> Text -> Record i -> (Maybe Value -> Bool)
        -> (Value -> Either Cause ()) -> (Value -> [Block] -> Either Cause a) -> i -> IO (Round s a)
conduct policy projecting required publish (Run op) end key inputs accepts checkRefused decode arg = driveWith publish op Fresh end $ do
  inputValue <- guardIO (evaluate (force (pack inputs arg)))
  case inputValue of
    Left _ -> failure InvalidInput Nothing
    Right args -> do
      pinned <- withEpoch (context cfg) pure
      version <- reviewEpoch op
      initial <- case required of
        _ | maybe False (/=pinned) version -> pure (Bad ContextChanged Nothing)
        Just (at,Requirement _ _ _) | not modern -> pure (Bad UnsupportedAgreement Nothing)
                                         | at/=pinned -> pure (Bad ContextChanged Nothing)
        _ -> startProfile op pinned end
      case initial of
        Bad e raw -> failReply pinned e raw
        Good {} -> resolve pinned args Invoke Nothing 0
  where
    cfg = settings op
    modern = profile cfg == July2026
    http = transport cfg == Http
    failReply pinned SessionExpired raw = pure (Expired pinned raw)
    failReply _ e raw = failure e raw

    resolve pinned args why state depth = pages [] Nothing Nothing False
      where
        pages seen found expiry rejected = do
          let params = object (case seen of [] -> []; c:_ -> ["cursor" .= (c::Text)])
          left <- remaining op
          listing <- if why == FollowUp && left < 2 then pure (Bad Unfunded Nothing)
                     else send op pinned end List "tools/list" params [] Nothing
          case listing of
            Bad e raw -> failReply pinned e raw
            Good page _ time -> case (get "tools" page, if modern then cache page else Just (fromInteger (end-time))) of
              (Just defs,Just ttl) | all identifiable (defs::[Value]) -> do
                let at = fromInteger time
                    expires = if ttl == 0 then expiry else Just (maybe (at+ttl) (min (at+ttl)) expiry)
                    selected = [d | d <- defs, get "name" d == Just key]
                    classify d | modern && http = maybe Eligible eligibility (field "inputSchema" d)
                               | otherwise = Eligible
                    candidates = [(classify d,d) | d <- selected]
                    excluded = rejected || any ((==Invalid) . fst) candidates
                    matches = [d | (Eligible,d) <- candidates] ++ maybe [] pure found
                if any (\(e,d) -> e/=Invalid && not (named d)) candidates then failure BadPage (Just page)
                else if any ((==Indeterminate) . fst) candidates then failure UnsupportedSchema (Just page) else case matches of
                  _:_:_ -> failure Ambiguous (Just page)
                  _ -> do
                    let candidate = case matches of [] -> Nothing; d:_ -> Just d
                    case field "nextCursor" page of
                      Just (String c)
                        | elem c seen -> failure CursorCycle Nothing
                        | length seen + 1 >= maxPages cfg -> failure PageLimit Nothing
                        | otherwise -> pages (c:seen) candidate expires excluded
                      Just _ -> failure BadPage (Just page)
                      Nothing -> case candidate of
                        Nothing | excluded -> failure UnsupportedSchema Nothing
                                | otherwise -> failure MissingTool Nothing
                        Just def -> case expires of
                          Just limit | at >= limit -> failure Stale Nothing
                          _ -> issue def time (maybe 0 (subtract at) expires)
              _ -> failure BadPage (Just page)
        identifiable d = case field "name" d of Just (String _) -> True; _ -> False
        named d = all (\k -> case field k d of Nothing -> True; Just (Object _) -> True; _ -> False) ["_meta","annotations"] && case (field "name" d,field "description" d) of
          (Just (String _),Nothing) -> True
          (Just (String _),Just (String _)) -> True
          _ -> False
        revisionValue def = if modern then revisionKey cfg >>= \k -> field "_meta" def >>= field k else Nothing
        validRevision def = case revisionValue def of
          Nothing -> True
          Just (String t) -> not (T.null (T.strip t))
          _ -> False
        issue def time ttl = do
          (sessionNo,_,pairing) <- readIORef (session op)
          case policy of
            Bound (Selection reviewed generation _ approved)
              | reviewed /= pinned || generation /= sessionNo -> failure ContextChanged Nothing
              | approved /= def -> failure OfferChanged (Just def)
            _ -> choose pairing def time ttl
        validExecution def = case field "execution" def of
          Nothing -> True
          Just x@(Object _) -> maybe True (\v -> v `elem` map String ["forbidden","optional","required"]) (field "taskSupport" x)
          _ -> False
        choose pairing def time ttl
          | not modern && pairing==Active True && not (validExecution def) = failure BadPage (Just def)
          | not modern && pairing==Active True && (field "execution" def >>= field "taskSupport")==Just (String "required") = failure TaskRequired (Just def)
          | not (validRevision def) = failure BadPage (Just def)
          | Just (_,Requirement vendor expected _) <- required,
            (field "_meta" def >>= field (vendorText vendor)) /= Just expected = failure OfferChanged (Just def)
          | Just (_,approved) <- state, approved /= describe def = failure OfferChanged (Just def)
          | otherwise = issueChecked def time ttl
        descriptions def = sort [(T.copy k,T.unwords (T.words d)) | k <- fields inputs,
            Just d <- [field "inputSchema" def >>= field "properties" >>= field k >>= get "description"]]
        describe def = Offer (T.copy key) (T.unwords . T.words <$> get "description" def)
                            (if modern then (revisionKey cfg >>= \k -> field "_meta" def >>= get k) else Nothing)
                            (descriptions def)
        issueChecked def time ttl = case projectInput . normalize <$> field "inputSchema" def of
          Just ins | not (supported ins && maybe True supportedOutput projectedOutput) -> failure UnsupportedSchema (Just def)
          Just ins | (compatible inputs ins || (projecting && null (fields inputs) && openEmpty ins)) && accepts projectedOutput -> do
            (epochNo,_,_) <- readIORef (session op)
            let plan = if modern && http then do
                  compiled <- compilePlan ins
                  hs <- headers compiled args
                  pure (("Mcp-Name",encodeHeader key):hs)
                  else Right []
            case plan of
              Left _ -> failure UnsupportedSchema (Just def)
              Right _ | Inspect make _ <- policy -> do
                let selected = Selection pinned epochNo (describe def) def
                prepared <- evaluate (force selected)
                pure (Stop (Accepted (make prepared) def))
              Right hs -> do
                let params = object (["name" .= key,"arguments" .= args] ++
                               applicationFields ++ maybe [] (retryFields . fst) state)
                result <- send op pinned end why "tools/call" params hs (Just (Stamp epochNo time ttl))
                case result of
                  Bad e raw -> failReply pinned e raw
                  Good v _ _ -> interpret pinned args (describe def) v depth
          _ -> case policy of
            Inspect _ out ->
              let received = projectInput . normalize <$> field "inputSchema" def
                  fits ins = compatible inputs ins || (projecting && null (fields inputs) && openEmpty ins)
                  whyFailed = if maybe False fits received
                    then explain OutputSchema out projectedOutput
                    else explain InputSchema (Just (schema inputs)) received
              in failure whyFailed (Just def)
            _ -> failure SchemaMismatch (Just def)
          where
            projectInput = if modern && http then id else ignoreMirrors
            -- November restricts only the root. July also admits scalar,
            -- array and unconstrained output declarations for text readers.
            supportedOutput out = supported out && (not projecting ||
              ((modern || field "type" out == Just (String "object")) && declared out))
            projectedOutput = ignoreMirrors . normalize <$> field "outputSchema" def
            -- Only strip annotations and the known dialect at schema positions.
            normalize (Object o) =
              let strip m = case KM.lookup "title" m of
                    Just (String _) -> KM.delete "title" m
                    _ -> m
                  base = case KM.lookup "$schema" o of
                    Just (String "https://json-schema.org/draft/2020-12/schema") -> KM.delete "$schema" o
                    _ -> o
                  adjust "properties" (Object ps) = Object (fmap normalize ps)
                  adjust _ v = v
                  ensure k v m = if KM.member k m then m else KM.insert k v m
                  cleaned = KM.mapWithKey adjust (strip base)
              in Object (if KM.lookup "type" o==Just (String "object") && KM.lookup "additionalProperties" o==Just (Bool False)
                  then ensure "required" (toJSON ([]::[Text]))
                    (ensure "properties" (object []) cleaned)
                  else cleaned)
            normalize v = v
    applicationFields = ["_meta" .= insert (vendorText vendor) value (object []) | Just (_,Requirement vendor _ value) <- [required]]
    retryFields token = ["requestState" .= (token::Text)]
    interpret pinned args summary v depth
      | modern && field "resultType" v == Just (String "input_required") =
          case (get "requestState" v,field "inputRequests" v) of
            (Just token,Nothing) | depth < 3 -> do
              let next = do
                    live <- withEpoch (context cfg) pure
                    if pinned /= live then failure ContextChanged Nothing
                    else resolve pinned args FollowUp (Just (token,summary)) (depth+1)
              left <- remaining op
              minimumId <- minimumFollowId op
              let mandatory = object (["name" .= key,"arguments" .= args] ++ applicationFields ++ retryFields token)
                  hs = if http then [("MCP-Protocol-Version",date July2026),("Mcp-Method","tools/call"),
                                     ("Mcp-Name",encodeHeader key)] else []
                  lowerBound = frameSize hs (bytes (rpc (Just minimumId) "tools/call" (addMeta July2026 mandatory)))
              if left < 2 || lowerBound > byteLimit cfg
                then failure Unfunded (Just v)
                else do
                  let n = depth+1
                  owner <- owned op (Awaiting n) (Just pinned) end $ \notify ->
                    driveWith notify op (Awaiting n) end next
                  pure (Continue n pinned v (Next summary owner))
            _ -> failure BadInteraction (Just v)
      | notElem (field "isError" v) [Nothing,Just (Bool True),Just (Bool False)] =
          failure InvalidEnvelope (Just v)
      | otherwise = case blocks v of
          Left e -> failure e (Just v)
          Right bs | field "isError" v == Just (Bool True) -> case checkRefused v of
                       Left e -> failure e (Just v)
                       Right () -> pure (Stop (Refused v))
                   | otherwise -> do
              value <- guardIO (evaluate (force (decode v bs)))
              case value of
                Left _ -> failure RefinementException (Just v)
                Right (Left e) -> failure e (Just v)
                Right (Right a) -> pure (Stop (Accepted a v))

-- Only the private owner reads this delivery. A worker never removes it.
peekNext :: Step s a -> IO (Maybe (Next s a))
peekNext (Step _ _ _ _ cell _ _) = tryReadMVar cell

prepareDisplay :: NFData a => Bool -> Maybe Requirement -> Client s -> Integer -> Text -> Record i -> i ->
                  ([Text] -> Either Text a) -> IO (Step s a)
prepareDisplay projecting required client end key inputs arg refine = do
  run@(Run op) <- newRun client
  pinned <- traverse (\req -> withEpoch (context (settings op)) (\n -> pure (n,req))) required
  let decode _ blocks' = first (Domain . short) (refine [t | TextBlock t <- blocks'])
  owned op Fresh (fst <$> pinned) end (\publish ->
    conduct Trusted projecting pinned publish run end key inputs (\out -> projecting || out==Nothing) (const (Right ())) decode arg)
