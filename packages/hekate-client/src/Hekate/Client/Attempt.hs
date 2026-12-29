{-# LANGUAGE OverloadedStrings, RoleAnnotations, RankNTypes #-}
-- Operation owner. A single lease covers negotiation, resolution and dispatch.
module Hekate.Client.Attempt where

import Control.Monad (when)
import Data.Maybe (listToMaybe)
import Control.Applicative ((<|>))
import Control.Concurrent.MVar
import Control.Concurrent (forkIOWithUnmask,myThreadId,threadDelay,killThread)
import Data.Unique (Unique,newUnique)
import Control.Exception (Exception(..),asyncExceptionFromException,asyncExceptionToException,throwTo,catch,catchJust)
import Control.Exception (SomeException, SomeAsyncException, throwIO, evaluate, try, finally, mask, onException, uninterruptibleMask_)
import Control.DeepSeq (NFData,force,deepseq)
import Data.Scientific (Scientific)
import GHC.Clock (getMonotonicTimeNSec)
import GHC.Generics (Generic)
import System.Timeout (timeout,Timeout)
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import Data.Aeson (Value(..), eitherDecodeStrict')
import qualified Data.ByteString as B
import Data.IORef
import Data.Text (Text)
import Hekate.Shared
import Hekate.Client.Runtime
import Hekate.Shared.Protocol

data Purpose = Handshake | Ready | Discover | List | Invoke | FollowUp | Recover
  deriving (Show,Eq,Generic)
instance NFData Purpose
data SchemaSide = InputSchema | OutputSchema deriving (Eq,Show,Generic)
instance NFData SchemaSide
data Cause = Busy | ClosedScope | AlreadyUsed | ContextChanged | Stale | Deadline | Late
  | Budget | TransportLost | Uncorrelated | InvalidEnvelope | SessionExpired
  | PeerError Int Text | SchemaMismatch | UnsupportedSchema | MissingTool | Ambiguous
  | BadPage | PageLimit | CursorCycle | BadDiscovery | BadContent | BadInteraction
  | UnsupportedBlock | InvalidInput | Domain Text | Declined | Abandoned | Interrupted
  | ReleaseFailure | UnsupportedAgreement | TaskRequired | OfferChanged | ClockFailure | IncompleteBody | UnsupportedMedia | BodyLost
  | SchemaConflict SchemaSide [Text] (Maybe Value) (Maybe Value)
  | OutputFailure [Text] Text | RefinementException | ReconnectRequired | Unfunded
  deriving (Show,Eq,Generic)
instance NFData Cause
data Phase = Fresh | Resolving | InFlight | Retiring Int | Awaiting Int | Complete | Terminated Cause
  deriving (Show,Eq,Generic)
instance NFData Phase
data Recovery = Recovering | Recovered | RecoveryFailed Cause deriving (Eq,Show,Generic)
instance NFData Recovery
data Release = Released | ReleaseFailed | ReleaseTimedOut | ReleaseDeadline | ReleaseInterrupted deriving (Eq,Show,Generic)
instance NFData Release
data Control = Control { pingId :: Value, postStatus :: Maybe Int, postCause :: Maybe Cause
                       , postRelease :: Maybe Release, postIssued :: Bool, postAbort :: Maybe Cause
                       , acknowledgement :: Maybe (Either Cause ()) } deriving (Eq,Show,Generic)
instance NFData Control
data Receipt = Receipt
  { purpose :: Purpose, requestId :: Maybe Int, methodName :: Text, revision :: Revision
  , epoch :: Int, evidence :: Evidence, status :: Maybe Int, cause :: Maybe Cause, pending :: Bool
  , recovery :: Maybe Recovery, bodyIssue :: Maybe Cause
  , exchangeRelease :: Maybe Release, controls :: [Control]
  } deriving (Eq,Show,Generic)
instance NFData Receipt
data History = History Int Phase [Receipt] deriving (Show,Eq,Generic)
instance NFData History
-- Production contexts serialize rotation with the authorization decision.
-- The IO provider variant exists for deterministic boundary probes.
data Context = Fixed | Managed (MVar Int) | Probe (IO Int)
newContext :: IO Context
newContext = Managed <$> newMVar 0
rotate :: Context -> IO ()
rotate (Managed gate) = modifyMVar_ gate $ \i ->
  if i == maxBound then fail "context exhausted" else pure $! i+1
rotate _ = fail "only managed contexts can rotate"
probeContext :: IO Int -> Context
probeContext = Probe
withEpoch :: Context -> (Int -> IO a) -> IO a
withEpoch Fixed k = k 0
withEpoch (Managed gate) k = withMVar gate k
withEpoch (Probe sample) k = sample >>= k

data Settings = Settings
  { profile :: Revision, transport :: Binding, now :: IO Integer
  , context :: Context, beforeIssue :: Purpose -> IO ()
  , maxAttempts :: Int, maxPages :: Int, byteLimit :: Int, closeGraceUs :: Int, sampleGraceUs :: Int, releaseGraceUs :: Int, revisionKey :: Maybe Text
  }
defaults :: Revision -> Binding -> IO Integer -> Settings
defaults rev via clock = Settings rev via clock Fixed (const (pure ())) 16 4 maxFrame 500000 50000 50000 Nothing

standardSettings :: Revision -> Binding -> Settings
standardSettings rev via = defaults rev via (deadlineAfter 0)

-- Acquisition ends at the response head. Body completion and release are
-- separate so the pairing can observe a status even if reading never finishes.
data BodyFailure = ShortBody | WrongMedia | ReadFailure deriving (Show,Eq)
type Entity = IO (Either BodyFailure B.ByteString)

-- Force both the choice and its payload while the adapter exception handler
-- is active. The entity contains a strict ByteString or a nullary failure.
-- Force the entire field list while synchronous adapter faults still belong
-- to this read. No field decoder can then run inside a journal update.
readEntity :: Headers -> Entity -> Entity
readEntity hs action = do
  _ <- evaluate (force hs)
  action >>= either (fmap Left . evaluate) (fmap Right . evaluate)

data ControlPost = ControlPost !Int Headers Entity (IO ())
data Incoming = Incoming !Int Headers Entity (IO ())
              | Interactive !Int Headers ((Value -> IO ()) -> Entity) (Value -> IO ControlPost) (IO ())

-- A body reader may retain its responder or run it on another thread.
-- Admit only one callback at a time, before inspecting its argument or
-- changing the ledger. An overlap rejects the reader even if it catches the
-- exception. No second control can displace an admitted or failed one.
data ReplyWindow = Reading | Posting !(MVar ()) | ReadFinished
data ReplyGate = ReplyGate !ReplyWindow !Bool  -- sticky reader failure

withReply :: IORef ReplyGate -> IO () -> IO ()
withReply gate action = mask $ \restore -> do
  done <- newEmptyMVar
  admitted <- atomicModifyIORef' gate $ \prior -> case prior of
    ReplyGate Reading False -> (ReplyGate (Posting done) False,True)
    ReplyGate active@Posting{} False -> (ReplyGate active True,False)
    _ -> (prior,False)
  let finish failed = do
        atomicModifyIORef' gate $ \(ReplyGate state fault) ->
          let next = case state of ReadFinished -> ReadFinished; _ -> Reading
          in (ReplyGate next (fault || failed),())
        putMVar done ()
  if not admitted then fail "reverse response unavailable" else do
    restore action `onException` finish True
    finish False

-- Called masked on every exit from the reader. A caller interruption may
-- reach the join repeatedly. Keep the first one and wait for the same post
-- to finish publishing its diagnosis and release, without blocking it.
closeReplies :: IORef ReplyGate -> IO (Maybe SomeException)
closeReplies gate = do
  active <- atomicModifyIORef' gate $ \(ReplyGate state fault) ->
    (ReplyGate ReadFinished fault,state)
  let await done first = do
        result <- try (readMVar done)
        case result of
          Left err -> await done (first <|> Just err)
          Right () -> pure first
  case active of
    Posting done -> await done Nothing
    _ -> pure Nothing

buffered :: IO Response -> IO Incoming
buffered action = do
  Response code hs b <- action
  pure (Incoming code hs (pure (Right b)) (pure ()))

httpConnection :: Revision -> (Maybe Int -> Frame -> IO Incoming) -> IO () -> IO () -> IO Connection
httpConnection rev open stop dispose = httpSessionConnection rev open stop (const dispose)

-- | Dispose with the last accepted, unexpired November HTTP session.
httpSessionConnection :: Revision -> (Maybe Int -> Frame -> IO Incoming) -> IO () -> (Maybe Text -> IO ()) -> IO Connection
httpSessionConnection rev open stop dispose = deferred rev Http (pure (Endpoint open stop dispose))

data Endpoint = Endpoint (Maybe Int -> Frame -> IO Incoming) (IO ()) (Maybe Text -> IO ())
data Connection = Connection (MVar Bool) (Maybe (Revision,Binding)) (IO Endpoint) Ticket
completion :: Connection -> Ticket
completion (Connection _ _ _ ticket) = ticket
awaitCompletion :: Ticket -> IO Cleanup
awaitCompletion (Ticket cell) = readMVar cell
pollCompletion :: Ticket -> IO (Maybe Cleanup)
pollCompletion (Ticket cell) = tryReadMVar cell
deferred :: Revision -> Binding -> IO Endpoint -> IO Connection
deferred rev via acquire = Connection <$> newMVar True <*> pure (Just (rev,via)) <*> pure acquire <*> (Ticket <$> newEmptyMVar)
connection :: Revision -> Binding -> (Maybe Int -> Frame -> IO Response) -> IO () -> IO () -> IO Connection
connection rev via dispatch stop dispose = deferred rev via (pure (Endpoint (\i f -> buffered (dispatch i f)) stop (const dispose)))
-- Deliberately profile-neutral, for in-memory tests only.
fixture :: Exchange -> IO Connection
fixture f = Connection <$> newMVar True <*> pure Nothing <*> pure (pure (Endpoint (const (buffered . f)) (pure ()) (const (pure ())))) <*> (Ticket <$> newEmptyMVar)

data Session = Cold | Negotiating | AwaitingReady | Active !Bool | Uncertain | Retired deriving (Eq,Show)
type SessionState = (Int,Maybe Text,Session)
data Owner = Owner Settings Endpoint (MVar ()) (MVar Bool) (IORef Int)
                   (IORef SessionState) Resources
data Resources = Resources
  { heldBytes :: IORef Int, outstanding :: IORef (Maybe (IO ()))
  , poisoned :: IORef (Maybe Release), clockFault :: IORef Bool, timerKey :: !Unique
  , retirementSession :: IORef (Maybe Text)
  }
type role Client nominal
newtype Client s = Client Owner
data Book = Book !Phase !Int [Receipt]
-- The admission gate contains no adapter, observer, or user action.
data Admission = Admission !Bool !(Maybe Int) !Bool !Integer
data Operation = Operation Owner Int (IORef Book) (IORef (Maybe Value)) (MVar Admission)
pinReview :: Operation -> Int -> IO ()
pinReview (Operation _ _ _ _ gate) version = modifyMVarMasked_ gate $ \(Admission alive _ busy n) ->
  pure $! Admission alive (Just version) busy n

-- No observer or callback takes this gate across IO. Only the bounded
-- reservation, publication and permission changes below hold it.
sealReview :: Operation -> IO ()
sealReview (Operation _ _ _ _ gate) = uninterruptibleMask_ $
  modifyMVarMasked_ gate $ \(Admission _ version busy n) ->
    pure $! Admission False version busy n
reviewEpoch :: Operation -> IO (Maybe Int)
reviewEpoch (Operation _ _ _ _ gate) = do
  Admission _ version _ _ <- readMVar gate
  pure version
reviewState :: Operation -> IO (Bool,Bool,Integer)
reviewState (Operation _ _ _ _ gate) = do
  Admission open _ running n <- readMVar gate
  pure (open,running,n)
claimReview :: Operation -> Integer -> IO Bool
claimReview (Operation _ _ _ _ gate) expected = modifyMVarMasked gate $ \a@(Admission open version busy n) ->
  if open && not busy && n==expected then pure (Admission True version True n,True)
  else pure (a,False)
releaseReview :: Operation -> IO Bool
releaseReview (Operation _ _ _ _ gate) = uninterruptibleMask_ $
  modifyMVarMasked gate $ \(Admission open version _ attempt) -> do
    let !next = Admission open version False (attempt+1)
    pure (next,open)
originalError :: Operation -> IO (Maybe Value)
originalError (Operation _ _ _ primary _) = readIORef primary
-- One mandatory list precedes a follow-up. Neither consumes an ID here.
minimumFollowId :: Operation -> IO Int
minimumFollowId (Operation (Owner _ _ _ _ counter _ _) _ _ _ _) = (+2) <$> readIORef counter

data Stamp = Stamp Int Integer Scientific deriving (Show,Eq)
data Answer = Good Value Headers Integer | Bad Cause (Maybe Value) deriving (Show,Eq)

newtype Ticket = Ticket (MVar Cleanup)
data Cleanup = AcquisitionFailed | Clean | StopFailed | DisposalFailed | BothFailed | Pending Ticket | Quarantined !Release !Cleanup
instance Show Cleanup where
  show (Quarantined why rest) = "Quarantined " ++ show why ++ " " ++ show rest
  show AcquisitionFailed = "AcquisitionFailed"
  show Clean = "Clean"
  show StopFailed = "StopFailed"
  show DisposalFailed = "DisposalFailed"
  show BothFailed = "BothFailed"
  show Pending{} = "Pending"

awaitCleanup :: Cleanup -> IO Cleanup
awaitCleanup (Pending (Ticket cell)) = readMVar cell
awaitCleanup done = pure done

withClient :: Settings -> Connection -> (forall s. Client s -> IO a) -> IO (a,Cleanup)
withClient cfg (Connection available kind acquire (Ticket done)) use
  | byteLimit cfg <= 0 || byteLimit cfg > maxFrame || maxAttempts cfg < 1 || maxAttempts cfg > 64 ||
    maxPages cfg < 1 || maxPages cfg > 16 || closeGraceUs cfg < 1 || sampleGraceUs cfg < 1 || releaseGraceUs cfg < 1 = fail "invalid limits"
  | profile cfg==July2026 && maybe False (not . applicationKey) (revisionKey cfg) = fail "invalid revision key"
  | maybe False (/= (profile cfg,transport cfg)) kind = fail "endpoint profile mismatch"
  | otherwise = mask $ \restore -> do
      free <- swapMVar available False
      if not free then fail "connection already acquired" else do
        lane <- newMVar ()
        live <- newMVar True
        closing <- newEmptyMVar
        endpoint@(Endpoint _ stop disposeSession) <- acquire `onException` putMVar done AcquisitionFailed
        resources <- Resources <$> newIORef 0 <*> newIORef Nothing <*> newIORef Nothing <*> newIORef False <*> newUnique <*> newIORef Nothing
        owner <- Owner cfg endpoint lane live <$> newIORef 0 <*> newIORef (0,Nothing,Cold) <*> pure resources
        let dispose = readIORef (retirementSession resources) >>= disposeSession
            supervise unmask = do
              -- An adapter can return a deferred close status. Demand it
              -- before leaving each handler so the ticket always has a writer.
              let attempt action = try (unmask (action >>= evaluate)) :: IO (Either SomeException ())
              takeMVar closing
              stopped <- attempt stop
              readMVar lane
              disposed <- attempt dispose
              fault <- readIORef (poisoned resources)
              putMVar done $! maybe id Quarantined fault $ case (stopped,disposed) of
                (Right (),Right ()) -> Clean
                (Left _,Right ()) -> StopFailed
                (Right (),Left _) -> DisposalFailed
                _ -> BothFailed
            -- Only a fixed-size reservation can hold this gate. No hooks,
            -- transport IO, clock reads, thread joins or evaluation of user data.
            close = do
              uninterruptibleMask_ $ do
                _ <- swapMVar live False
                putMVar closing ()
              maybe (Pending (Ticket done)) id <$> timeout (closeGraceUs cfg) (readMVar done)
        _ <- forkIOWithUnmask (\unmask -> supervise unmask) `onException` ((stop `finally` dispose) `finally` putMVar done AcquisitionFailed)
        answer <- restore (use (Client owner)) `onException` close
        release <- close
        pure (answer,release)

fresh :: IORef Int -> IO Int
fresh ref = atomicModifyIORef' ref (\i -> (i+1,i+1))

begin :: Client s -> IO Operation
begin (Client owner@(Owner _ _ _ _ counter _ _)) = Operation owner <$> fresh counter <*> newIORef (Book Fresh 0 []) <*> newIORef Nothing <*> newMVar (Admission True Nothing False 0)

settings :: Operation -> Settings
settings (Operation (Owner cfg _ _ _ _ _ _) _ _ _ _) = cfg
rememberSession :: Operation -> Maybe Text -> IO ()
rememberSession (Operation (Owner cfg _ _ _ _ _ res) _ _ _ _) sid =
  when (transport cfg == Http) $ writeIORef (retirementSession res) $ case sid of
    Just token | not (T.null token) && T.all (\c -> c >= '!' && c <= '~') token -> Just token
    _ -> Nothing

session :: Operation -> IORef SessionState
session (Operation (Owner _ _ _ _ _ ref _) _ _ _ _) = ref
current :: Operation -> IO History
current op = readJournal (journal op)
data Journal = Journal !Int !(IORef Book) !(MVar Bool) !(IORef (Maybe Release))
journal :: Operation -> Journal
journal (Operation (Owner _ _ _ open _ _ res) ident rs _ _) = Journal ident rs open (poisoned res)
readJournal :: Journal -> IO History
readJournal (Journal ident rs open fault) = do
  -- Seal unused rounds once. A later local action cannot replace an
  -- endpoint disposition that was already reported as terminal.
  active <- readMVar open
  broken <- readIORef fault
  let reason = if broken /= Nothing then Just ReconnectRequired else if active then Nothing else Just ClosedScope
      seal old@(Book p n rows) = case (p,reason) of
        (Awaiting _,Just e) -> Book (Terminated e) n rows
        (Fresh,Just e) -> Book (Terminated e) n rows
        _ -> old
  Book p _ rows <- case reason of
    Nothing -> readIORef rs
    Just _ -> atomicModifyIORef' rs (\b -> let new = seal b in (new,new))
  evaluate (force (History ident p (reverse rows)))
inUse :: Client s -> IO Int
inUse (Client (Owner _ _ _ _ _ _ used)) = readIORef (heldBytes used)


sampleClock :: Settings -> Resources -> IO Integer
sampleClock cfg res = do
  sampled <- try (now cfg >>= evaluate)
  case sampled of
    Right t -> pure t
    Left (e::SomeException) -> do
      case (fromException e :: Maybe SomeAsyncException,fromException e :: Maybe Timeout) of
        (Nothing,Nothing) -> writeIORef (clockFault res) True
        _ -> pure ()
      throwIO e

-- Only our watchdog owns a protocol cutoff. A caller's timeout is external.
newtype Cutoff = Cutoff Unique
instance Show Cutoff where show _ = "operation deadline"
instance Exception Cutoff where
  toException = asyncExceptionToException
  fromException = asyncExceptionFromException

ownCutoff :: Resources -> SomeException -> Bool
ownCutoff res e = case fromException e of
  Just (Cutoff key) -> key == timerKey res
  _ -> False

operationTimer :: Resources -> Int -> IO a -> IO (Maybe a)
operationTimer res delay work = mask $ \restore -> do
  target <- myThreadId
  let ours e = if ownCutoff res e then Just () else Nothing
      timer = threadDelay delay >> throwTo target (Cutoff (timerKey res))
  catchJust ours (do
    tid <- forkIOWithUnmask (\unmask -> unmask timer)
    -- The private timer only waits or sends an interruptible exception.
    (Just <$> restore work) `finally` uninterruptibleMask_ (killThread tid))
    (const (pure Nothing))

-- Keep injected IO outside the managed epoch lock. Probe ordering is explicit.
atIssue :: Settings -> Resources -> (Int -> Integer -> IO a) -> IO a
atIssue cfg res k = case context cfg of
  Probe probe -> do
    epochNo <- probe
    sampleClock cfg res >>= k epochNo
  ctx -> do
    tick <- sampleClock cfg res
    withEpoch ctx (\epochNo -> k epochNo tick)

-- Only one parent can own this slot. Remove the action before running it.
drainExchange :: Resources -> IO ()
drainExchange res = do
  action <- atomicModifyIORef' (outstanding res) (\a -> (Nothing,a))
  maybe (pure ()) id action

releaseOnce :: Settings -> Resources -> (Release -> IO ()) -> IO () -> IO ()
releaseOnce cfg res record action = mask $ \restore -> do
  -- Check a deferred unit under both the release timer and the same
  -- exception policy as the IO itself, before publishing the receipt.
  outcome <- try (restore (timeout (releaseGraceUs cfg) (guardIO (action >>= evaluate))))
  let publish result = do
        if result == Released then pure () else atomicModifyIORef' (poisoned res) (\prior -> (maybe (Just result) Just prior,()))
        record result
  case outcome of
    Right (Just (Right ())) -> publish Released
    Right (Just (Left _)) -> publish ReleaseFailed
    Right Nothing -> publish ReleaseTimedOut
    Left (e::SomeException) -> do
      publish (if ownCutoff res e then ReleaseDeadline else ReleaseInterrupted)
      throwIO e

-- One owner from initialization through settlement. Only a pre-issue
-- interruption or transport failure can return the same permit.
segment :: Operation -> Phase -> Integer -> (a -> IO ()) -> (Cause -> a -> a) -> IO (Phase,a,Maybe (IO Recovery),Maybe Int) -> IO (Either Cause a)
segment (Operation (Owner cfg _ lane live _ _ res) _ ref _ interaction) expected end publish deny work =
  mask $ \restore -> do
    got <- tryTakeMVar lane
    let finish p = atomicModifyIORef' ref $ \(Book actual n rs) ->
          let next = case (expected,actual,p) of
                (Awaiting _,Resolving,Terminated e)
                  | n + 2 <= maxAttempts cfg && elem e [TransportLost,Interrupted] -> expected
                _ -> p
          in (Book next n rs,())
        run = do
          open <- readMVar live
          quarantine <- readIORef (poisoned res)
          writeIORef (clockFault res) False
          won <- atomicModifyIORef' ref $ \b@(Book p n rs) ->
            if open && quarantine==Nothing && p == expected then (Book Resolving n rs,True) else (b,False)
          if not won then pure (Left (if quarantine/=Nothing then ReconnectRequired else if not open then ClosedScope else AlreadyUsed)) else do
            let timed = do
                  sample <- timeout (sampleGraceUs cfg) (sampleClock cfg res)
                  case sample of
                    Nothing -> pure (Left ClockFailure)
                    Just t | t >= end -> pure (Left Deadline)
                    Just t -> do
                      let delay = fromInteger (min (toInteger (maxBound::Int)) (1000 * (end-t)))
                      origin <- getMonotonicTimeNSec
                      result <- operationTimer res delay work
                      pure (maybe (Left Deadline) (Right . (origin,delay,)) result)
                primary fallback = do
                  broken <- readIORef (clockFault res)
                  Book _ _ rows <- readIORef ref
                  pure $ case rows of
                    r:_ | cause r == Just SessionExpired -> SessionExpired
                        | cause r == Just ClockFailure -> ClockFailure
                    _ -> if broken then ClockFailure else fallback
                note outcome = outcome `deepseq` atomicModifyIORef' ref (\(Book phase n rs) ->
                  let attach r | recovery r == Just Recovering = r {recovery=Just outcome}
                               | otherwise = r
                      updated = map attach rs
                  in updated `deepseq` (Book phase n updated,()))
                abandon reason = do
                  actual <- primary reason
                  finish (Terminated actual)
                  note (RecoveryFailed reason)
                maintain origin limit recover = do
                  elapsed <- (\t -> fromIntegral ((t-origin) `div` 1000)) <$> getMonotonicTimeNSec
                  let left = limit - elapsed
                  fault <- readIORef (poisoned res)
                  result <- if fault /= Nothing then pure (Just (Right (RecoveryFailed ReleaseFailure)))
                    else if left <= 0 then pure Nothing else restore (operationTimer res left (guardIO recover))
                  drainExchange res
                  broken <- readIORef (clockFault res)
                  retired <- readIORef (poisoned res)
                  note $ if retired /= Nothing then RecoveryFailed ReleaseFailure else case result of
                    Nothing -> RecoveryFailed Deadline
                    Just (Left _) -> RecoveryFailed (if broken then ClockFailure else TransportLost)
                    Just (Right outcome) -> outcome
            answer <- restore timed `onException` abandon Interrupted
            case answer of
              Left reason -> do
                actual <- primary reason
                abandon reason
                pure (Left actual)
              Right (origin,limit,(p,a,post,pinnedEpoch)) -> do
                let commit phase value = do
                      finish phase
                      Book actual _ _ <- readIORef ref
                      -- A retryable preflight leaves this generation unspent.
                      if actual == expected then pure () else publish value
                    refuse reason = do
                      let value = deny reason a
                      commit (Terminated reason) value
                      pure (Right value)
                    permit n = do
                      finish (Retiring n)
                      drainExchange res
                      fault <- readIORef (poisoned res)
                      elapsed <- (\t -> fromIntegral ((t-origin) `div` 1000)) <$> getMonotonicTimeNSec
                      if fault /= Nothing then refuse ReconnectRequired
                      else if elapsed >= limit then refuse Deadline
                      else do
                        tick <- restore (timeout (limit-elapsed) (sampleClock cfg res))
                        case tick of
                          Nothing -> refuse Deadline
                          Just t | t >= end -> refuse Deadline
                          _ -> do
                            -- No user code under the close gate.
                            withEpoch (context cfg) $ \liveEpoch ->
                              if Just liveEpoch /= pinnedEpoch then refuse ContextChanged
                              else withMVar live $ \active ->
                                if not active then refuse ClosedScope else
                                  withMVar interaction $ \(Admission alive _ _ _) ->
                                    if alive then commit (Awaiting n) a >> pure (Right a)
                                    else refuse Abandoned
                case p of
                  Awaiting n -> permit n `onException` (do
                    broken <- readIORef (clockFault res)
                    _ <- refuse (if broken then ClockFailure else Interrupted)
                    pure ())
                  _ -> do
                    commit p a
                    (drainExchange res >> maybe (pure ()) (maintain origin limit) post)
                      `onException` note (RecoveryFailed Interrupted)
                    pure (Right a)
    case got of
      Nothing -> pure (Left Busy)
      Just () -> (run `finally` drainExchange res) `finally` putMVar lane ()

-- A local owner can explicitly stop an unissued or waiting round even
-- when the connection lane belongs to a different operation.
abandonRound :: Operation -> Phase -> Cause -> IO Bool
abandonRound (Operation (Owner _ _ _ open _ _ res) _ ref _ _) expected reason =
  withMVar open $ \active -> do
    broken <- readIORef (poisoned res)
    atomicModifyIORef' ref $ \b@(Book p n rows) ->
      if p/=expected then (b,False)
      else if broken/=Nothing then (Book (Terminated ReconnectRequired) n rows,False)
      else if not active then (Book (Terminated ClosedScope) n rows,False)
      else (Book (Terminated reason) n rows,True)

remaining :: Operation -> IO Int
remaining op@(Operation _ _ ref _ _) = do
  Book _ n _ <- readIORef ref
  pure (maxAttempts (settings op) - n)

frameSize :: Headers -> B.ByteString -> Int
frameSize hs body = B.length body + sum [B.length (encodeUtf8 k) + B.length (encodeUtf8 v) + 4 | (k,v) <- hs]

send :: Operation -> Int -> Integer -> Purpose -> Text -> Value -> Headers -> Maybe Stamp -> IO Answer
send (Operation (Owner cfg (Endpoint dispatch _ _) _ open counter sess res) _ ledger primary interaction)
     pinned deadline why method params extra observed = mask $ \restore -> do
  drainExchange res
  quarantine <- readIORef (poisoned res)
  let used = heldBytes res
      rev = profile cfg
      modern = rev == July2026
      http = transport cfg == Http
  rid <- if why == Ready then pure Nothing else Just <$> fresh counter
  (generation,sid,_) <- readIORef sess
  let raw = bytes (rpc rid method (addMeta rev params))
      standard
        | not http = []
        | modern = [("MCP-Protocol-Version",date rev),("Mcp-Method",method)]
        | method == "initialize" = []
        | otherwise = ("MCP-Protocol-Version",date rev):maybe [] (\v -> [("Mcp-Session-Id",v)]) sid
      out = Frame (standard ++ extra) raw
      row = Receipt why rid method rev generation PossiblyIssued Nothing Nothing True Nothing Nothing Nothing []
      reserve = atomicModifyIORef' ledger $ \b@(Book p n rs) ->
        if n >= maxAttempts cfg then (b,False) else
          (Book (if elem why [Invoke,FollowUp] then InFlight else p) (n+1) (row:rs),True)
      settle ev code problem = problem `deepseq` atomicModifyIORef' ledger $ \b@(Book p n rs) -> case rs of
        r:rest | pending r -> (Book p n (r {evidence=ev,status=code,cause=problem,pending=False}:rest),())
        _ -> (b,())
      whenExpired code
        | not modern && http && sid /= Nothing && method /= "initialize" && code == 404 =
            writeIORef (retirementSession res) Nothing >> writeIORef sess (generation,Nothing,Uncertain)
        | otherwise = pure ()
      validResultMeta value = case field "_meta" value of
        Nothing -> True
        Just (Object _) | not modern -> True
        Just (Object _) -> case meta "serverInfo" value of
          Nothing -> True
          Just info -> case (get "name" info,get "version" info) of
            (Just (_::Text),Just (_::Text)) -> True
            _ -> False
        _ -> False
      validType result = case field "resultType" result of
        Nothing -> True -- older senders omit the complete discriminator
        Just (String "complete") -> True
        Just (String "input_required") -> modern && method == "tools/call"
        _ -> False
      -- A second 404 on repair readiness belongs to the first expired
      -- receipt. Initial readiness can itself be the original expiry.
      ownsRecovery rest = why /= Recover && not (why == Ready && any ((==Recover) . purpose) rest)
      receive code hs bodyFault body received = do
        let bad e = settle PossiblyIssued (Just code) (Just e) >> pure (Bad e Nothing)
            accept value = do
              settle Correlated (Just code) (case value of Bad e _ -> Just e; _ -> Nothing)
              pure value
        let over = frameSize hs body > byteLimit cfg
            expired = not modern && http && sid /= Nothing && method /= "initialize" && code == 404
            expire ev issue rawError = do
              -- Keep one admitted session error on the run, outside the compact history.
              rawError `deepseq` atomicModifyIORef' primary (\prior -> (case prior of Nothing -> rawError; Just _ -> prior,()))
              atomicModifyIORef' ledger $ \b@(Book p n rs) -> case rs of
                r:rest | pending r -> (Book p n (r {evidence=ev,status=Just code,cause=Just SessionExpired,
                      pending=False,bodyIssue=issue,recovery=if ownsRecovery rest then Just Recovering else Nothing}:rest),())
                _ -> (b,())
              pure (Bad SessionExpired rawError)
        if expired then
          if bodyFault /= Nothing then expire PossiblyIssued bodyFault Nothing
          else if over then expire PossiblyIssued (Just Budget) Nothing
          else if received >= deadline then expire PossiblyIssued (Just Late) Nothing
          else case eitherDecodeStrict' body of
            Right v | field "jsonrpc" v == Just (String "2.0"), Just i <- rid, get "id" v == Just i,
                      field "result" v == Nothing, field "method" v == Nothing,
                      Just err@(Object _) <- field "error" v,
                      Just (_::Int) <- get "code" err, Just (_::Text) <- get "message" err ->
                        expire Correlated Nothing (Just err)
            _ -> expire PossiblyIssued Nothing Nothing
        else if bodyFault /= Nothing then bad (maybe BodyLost id bodyFault)
        else if over then bad Budget
        else if received >= deadline then bad Late
        else if why == Ready && ack code hs (Right body) == Nothing
          then settle PossiblyIssued (Just code) Nothing >> pure (Good Null hs received)
        else if why == Ready then bad InvalidEnvelope
        else case eitherDecodeStrict' body of
          Right v | field "jsonrpc" v == Just (String "2.0"), get "id" v == rid, rid /= Nothing, field "method" v == Nothing ->
            case (field "result" v,field "error" v) of
              (Just result@(Object _),Nothing) | code == 200 && validResultMeta result &&
                validType result ->
                   accept (Good result hs received)
              (Nothing,Just err@(Object _)) | Just n <- get "code" err, Just msg <- get "message" err ->
                accept (Bad (PeerError n (T.copy (T.take 160 msg))) (Just err))
              _ -> accept (Bad InvalidEnvelope (Just v))
          _ -> bad Uncorrelated
      changeRow f = changeWithPrior (const f)
      changeWithPrior f = atomicModifyIORef' ledger $ \b@(Book p n rs) -> case rs of
        r:rest -> let updated = f rest r in updated `deepseq` (Book p n (updated:rest),())
        _ -> (b,())
      changePost f = changeRow $ \r -> case controls r of
        c:cs -> r {controls=f c:cs}
        [] -> r
      controlFault = do
        Book _ _ rows <- readIORef ledger
        pure $ case rows of
          r:_ | cause r == Just SessionExpired -> Just SessionExpired
              | c:_ <- controls r -> case postCause c of
                  Just e -> Just e
                  Nothing | Just e <- postAbort c -> Just e
                          | Just u <- postRelease c, u/=Released -> Just ReleaseFailure
                          | otherwise -> Nothing
          _ -> Nothing
      ack code hs delivered = case delivered of
        Left ShortBody -> Just IncompleteBody
        Left WrongMedia -> Just UnsupportedMedia
        Left ReadFailure -> Just BodyLost
        Right b | frameSize hs b > byteLimit cfg -> Just Budget
                | code == 202 && B.null b -> Nothing
                | otherwise -> Just InvalidEnvelope
      respond callbackError post value = mask $ \resumeIO -> do
        readIORef callbackError >>= mapM_ throwIO
        Book _ _ rows <- readIORef ledger
        let ident = maybe Null id (field "id" value)
        if modern || not http || maybe True ((>=8) . length . controls) (listToMaybe rows) ||
             frameSize standard (bytes value) > byteLimit cfg
          then fail "unsupported or excessive reverse traffic" else pure ()
        changeRow (\r -> r {controls=Control ident Nothing Nothing Nothing False Nothing Nothing:controls r})
        let failed whyFailed = changePost (\c -> c {postCause=Just whyFailed})
            admit = atIssue cfg res $ \ctx tick -> do
              fault <- readIORef (poisoned res)
              if ctx/=pinned then pure (Just ContextChanged)
              else if tick>=deadline then pure (Just Deadline)
              else if fault/=Nothing then pure (Just ReconnectRequired)
              else withMVar open $ \active ->
                if active then changePost (\c -> c {postIssued=True}) >> pure Nothing
                else pure (Just ClosedScope)
            issuePost = do
              opened <- guardIO (resumeIO (post value >>= evaluate))
              case opened of
                Left _ -> failed TransportLost
                Right (ControlPost code hs entity release) -> do
                  let expired = code==404 && sid/=Nothing && method/="initialize"
                      releasePost = releaseOnce cfg res
                        (\result -> changePost (\c -> c {postRelease=Just result})) release
                  whenExpired code
                  changePost (\c -> c {postStatus=Just code})
                  if expired then do
                    changeRow (\r -> r {cause=Just SessionExpired})
                    failed SessionExpired
                    releasePost
                  else (do
                    received <- guardIO (resumeIO
                      (readEntity hs entity >>= evaluate . force . ack code hs))
                    let diagnosis = either (const (Just BodyLost)) id received
                    changePost (\c -> c {postCause=diagnosis,acknowledgement=Just (maybe (Right ()) Left diagnosis)})) `finally` releasePost
        attempted <- try (admit >>= maybe issuePost failed)
        case attempted of
          Left (e::SomeException) -> do
            broken <- readIORef (clockFault res)
            let reason | ownCutoff res e = Deadline
                       | broken = ClockFailure
                       | otherwise = Interrupted
            changePost (\c -> c {postAbort=Just reason})
            -- Carry the original clock exception past the enclosing adapter
            -- guard even if the body reader catches the callback failure.
            if broken then writeIORef callbackError (Just e) else pure ()
            throwIO e
          Right () -> pure ()
        fault <- controlFault
        if fault==Nothing then pure () else fail "ping rejected"
      publish = do
        -- Demand the constructor and its strict status before transferring
        -- release ownership. The head's fields and body are separate reads.
        result <- guardIO (restore (dispatch rid out >>= evaluate))
        case result of
          Left _ -> settle PossiblyIssued Nothing (Just TransportLost) >> pure (Bad TransportLost Nothing)
          Right incoming -> do
            callbackError <- newIORef Nothing
            replies <- newIORef (ReplyGate Reading False)
            let (code,hs,readBody,release) = case incoming of
                  Incoming c h body retire -> (c,h,body,retire)
                  Interactive c h body post retire ->
                    (c,h,body (withReply replies . respond callbackError post),retire)
                expired = not modern && http && sid /= Nothing && method /= "initialize" && code==404
                headOnly r = r {status=Just code,cause=if expired then Just SessionExpired else Nothing}
                abort reason = changeWithPrior $ \rest r ->
                  let lost = cause r==Just SessionExpired
                  in if not (pending r) then r else r {pending=False,bodyIssue=Just reason,
                      cause=if lost then Just SessionExpired else Just reason,
                      recovery=if lost && ownsRecovery rest then Just (RecoveryFailed reason) else Nothing}
                interrupted broken err
                  | ownCutoff res err = Deadline
                  | Just (_::Timeout) <- fromException err = Interrupted
                  | Just (_::SomeAsyncException) <- fromException err = Interrupted
                  | broken = ClockFailure
                  | otherwise = BodyLost
                consume = do
                  whenExpired code
                  changeRow headOnly
                  if expired then writeIORef replies (ReplyGate ReadFinished False) else pure ()
                  delivery <- try @SomeException (guardIO (restore (readEntity hs readBody)))
                  interruptedJoin <- closeReplies replies
                  delivered <- either throwIO pure delivery
                  readIORef callbackError >>= mapM_ throwIO
                  mapM_ throwIO interruptedJoin
                  child <- controlFault
                  ReplyGate _ readerFailed <- readIORef replies
                  -- Busy denotes pre-issue lane contention. A rejected
                  -- overlap after issue is a reader failure, never a retry.
                  let fault = child <|> (if readerFailed then Just BodyLost else Nothing)
                  received <- restore (sampleClock cfg res)
                  case fault of
                    Just SessionExpired | not expired -> do
                      changeWithPrior $ \rest r -> r {pending=False,cause=Just SessionExpired,
                        recovery=if ownsRecovery rest then Just Recovering else Nothing}
                      pure (Bad SessionExpired Nothing)
                    Just e | not expired -> receive code hs (Just e) B.empty received
                    _ -> case delivered of
                      Right (Right body) -> receive code hs Nothing body received
                      Right (Left ShortBody) -> receive code hs (Just IncompleteBody) B.empty received
                      Right (Left WrongMedia) -> receive code hs (Just UnsupportedMedia) B.empty received
                      _ -> receive code [] (Just BodyLost) B.empty received
            writeIORef (outstanding res) (Just (releaseOnce cfg res
              (\released -> changeRow (\r -> r {exchangeRelease=Just released})) release))
            out' <- try consume
            case out' of
              Left (err::SomeException) -> do
                broken <- readIORef (clockFault res)
                abort (interrupted broken err)
                throwIO err
              Right value -> pure value
      run = do
        restore (beforeIssue cfg why >>= evaluate)
        decision <- atIssue cfg res $ \ctx tick -> do
          let valid (Stamp gen at ttl) = gen == generation && tick >= at && (ttl == 0 || fromInteger (tick-at) < ttl)
          if ctx /= pinned then pure (Left ContextChanged)
          else if step tick deadline Held Issue /= (Writing,[BeginWrite]) then pure (Left Deadline)
          else if maybe False (not . valid) observed then pure (Left Stale)
          else withMVar open $ \alive -> if not alive then pure (Left ClosedScope) else do
            withMVar interaction $ \(Admission active _ _ _) ->
              if not active && why `elem` [Discover,List,Invoke,FollowUp]
              then pure (Left Abandoned)
              else do
                won <- reserve
                pure (if won then Right () else Left Budget)
        case decision of
          Left e -> pure (Bad e Nothing)
          Right () -> publish `catch` \err -> do
            settle PossiblyIssued Nothing (Just (if ownCutoff res err then Deadline else Interrupted))
            throwIO err

  t <- sampleClock cfg res
  let account = frameSize (standard ++ extra) raw
  if quarantine /= Nothing then pure (Bad ReconnectRequired Nothing)
  else if account > byteLimit cfg then pure (Bad Budget Nothing)
  else if step t deadline Queued Claim /= (Held,[]) then pure (Bad Deadline Nothing)
  else (writeIORef used account >> run) `finally` writeIORef used 0
