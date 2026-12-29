{-# LANGUAGE OverloadedStrings, GADTs, PatternSynonyms, RankNTypes, RoleAnnotations #-}
-- The whole application-facing client. No continuation leaves the owner.
module Hekate.Client
  ( Settings(..), standardSettings, defaults, connection, fixture, httpSessionConnection, httpConnection
  , Incoming(..), ControlPost(..), BodyFailure(..)
  , stdio, stdioObserved, Monitor, awaitReader, controlFailure, ControlFailure(..)
  , Client, Connection, withClient, Cleanup(..), Ticket, completion, awaitCompletion, awaitCleanup
  , Context, newContext, rotate, usingContext
  , Request, request, readText, requiring
  , Interaction, withInteraction, snapshot, Snapshot(..), State(..), Choice, generation, choiceEpoch, proposal
  , withReviewed, Declaration(..), ReviewFailure(..), SchemaSide(..)
  , Supervisor, newSupervisor, supervise, ReviewMode(..), Turn(..), Consent(..), Supervised(..)
  , Work, authorize, execute, Execution(..), refuse, Refusal(..)
  , Watch, watch, snapshotAndWatch, observe, Observation(..), RoundId, roundIndex, RoundResult(..), History(..), Phase(..), Outcome(..), Cause(..), Evidence(..)
  , Receipt(..), Purpose(..), Control(..), Release(..), Recovery(..), Offer(..), effectEvidence
  ) where
import Control.Concurrent.MVar
import Control.DeepSeq (NFData,force)
import System.Timeout (timeout)
import Control.Exception (finally, mask, evaluate, uninterruptibleMask_)
import Data.Aeson (Value)
import Data.Text (Text)
import Data.Unique (Unique,newUnique)
import Hekate.Shared (Revision(..), Definition, VendorKey, display)
import Hekate.Shape (Record)
import Hekate.Shared.Protocol (pattern Product, pattern Display, guardIO)
import qualified Hekate.Shared.Protocol as Contract
import Hekate.Client.Stdio (stdio, stdioObserved, Monitor, awaitReader, controlFailure, ControlFailure(..))
import Hekate.Client.Attempt (Client(..),Owner(..),Settings(..),Context,rotate,newContext,
  withClient, standardSettings, defaults, connection, fixture, httpSessionConnection, httpConnection,
  Incoming(..), ControlPost(..), BodyFailure(..), Cleanup(..),Ticket,completion,awaitCompletion,awaitCleanup,
  Connection,History(..),Phase(..),Cause(..),SchemaSide(..),Receipt(..),Purpose(..),Control(..),Release(..),Recovery(..))
import Hekate.Client.Engine (Evidence(..),Offer(..),Outcome(..),effectEvidence)
import qualified Hekate.Client.Engine as C

usingContext :: Context -> Settings -> Settings
usingContext ctx cfg = cfg {context=ctx}

data Request a where
  Request :: NFData a => Bool -> Maybe C.Requirement -> Definition i o -> i -> (o -> Either Text a) -> Request a

request :: NFData a => Definition i o -> i -> (o -> Either Text a) -> Request a
request = Request False Nothing

-- Consumer-only projection. A publisher still declares its exact output.
readText :: Text -> Record i -> i -> Either Text (Request [Text])
readText key input args = do
  def <- display key "" input
  pure (Request True Nothing def args Right)


requiring :: VendorKey -> Value -> Value -> Request a -> Either Text (Request a)
requiring key expected supplied (Request projection Nothing def args decode) =
  Right (Request projection (Just (C.Requirement key expected supplied)) def args decode)
requiring _ _ _ _ = Left "this request already has a required agreement"

-- Identity changes on every new round and every returned grant.
data RoundId = RoundId !Unique !Int deriving Eq
roundIndex :: RoundId -> Int
roundIndex (RoundId _ n) = n
data Choice = Choice !RoundId !Integer !(Maybe Int) !(Maybe Offer) deriving Eq
generation :: Choice -> Int
generation (Choice rid _ _ _) = roundIndex rid
choiceEpoch :: Choice -> Maybe Int
choiceEpoch (Choice _ _ n _) = n
proposal :: Choice -> Maybe Offer
proposal (Choice _ _ _ summary) = summary

data State a = Offered !Choice | Executing | Ended !(Outcome a)
data Snapshot a = Snapshot !History !(State a)
data Execution = Updated | Contended | Superseded | PreflightFailed !Cause deriving (Eq,Show)
data Refusal = RefusedLocally | InProgress | NoLongerAvailable deriving (Eq,Show)

type role Interaction nominal nominal
newtype Interaction s a = Interaction (MVar (Cursor s a))
-- Open and running are independent. Terminal publication can precede worker exit.
data Cursor s a = Cursor !Choice !(C.Step s a)
type role Work nominal
data Work s = Work !(MVar (IO Execution))
data Watch a = Watch !RoundId !(C.Observer a)
data RoundResult a = PendingRound | HandedOff !Int | Settled !(Outcome a) | Stopped !Cause deriving (Eq,Show)
data Observation a = Observation !RoundId !History !(RoundResult a) deriving Eq

observe :: Watch a -> IO (Observation a)
observe (Watch rid view) = do
  Just h@(History _ p _) <- C.callHistory view
  result <- C.pollResult view
  evaluate $ case result of
    Just (C.Finished latest out) -> Observation rid latest (Settled out)
    Just (C.NeedsInput latest) -> Observation rid latest (HandedOff (roundIndex rid+1))
    Nothing | Terminated e <- p -> Observation rid h (Stopped e)
            | otherwise -> Observation rid h PendingRound

watch :: Interaction s a -> IO (Watch a)
watch owner = snd <$> snapshotAndWatch owner

-- A detached view only. There is no operation that accepts a caller's
-- Declaration as proof of what a peer advertised.
data Declaration = Declaration { advertised :: !Offer, toolDeclaration :: !Value,
                                 preparationHistory :: !History } deriving (Eq,Show)
data ReviewFailure = ReviewFailure !Cause !(Maybe History) !(Maybe Value) deriving (Eq,Show)

withReviewed :: Client s -> Integer -> Request a ->
                (Declaration -> Interaction s a -> IO b) -> IO (Either ReviewFailure b)
withReviewed = reviewedVia id

reviewedVia :: (forall x. IO x -> IO x) -> Client s -> Integer -> Request a ->
               (Declaration -> Interaction s a -> IO b) -> IO (Either ReviewFailure b)
reviewedVia serial client@(Client (Owner cfg _ _ _ _ _ _)) end
            requestValue@(Request projection terms def args _) use =
  case (terms,profile cfg) of
    (Just _,November2025) -> pure (Left (ReviewFailure UnsupportedAgreement Nothing Nothing))
    _ -> do
      resolved <- serial $ case def of
        Product spec -> C.selectTool client end terms False (Contract.name spec)
                          (Contract.input spec) (Just (Contract.output spec)) args
        Display key _ ins -> C.selectTool client end terms projection key ins Nothing args
      case resolved of
        Left (why,h,raw) -> pure (Left (ReviewFailure why (Just h) raw))
        Right (selection@(C.Selection _ _ summary raw),h) -> do
          let declared = Declaration summary raw h
          answer <- enter (Just selection) client end requestValue (use declared)
          pure $ case answer of
            Left why -> Left (ReviewFailure why (Just h) Nothing)
            Right value -> Right value

withInteraction :: Client s -> Integer -> Request a -> (Interaction s a -> IO b) -> IO (Either Cause b)
withInteraction = enter Nothing

enter :: Maybe C.Selection -> Client s -> Integer -> Request a ->
         (Interaction s a -> IO b) -> IO (Either Cause b)
enter selected client@(Client (Owner cfg _ _ _ _ _ _)) end (Request projection req def args decode) use =
  case (req,profile cfg) of
    (Just _,November2025) -> pure (Left UnsupportedAgreement)
    _ -> do
      sample <- guardIO (timeout (sampleGraceUs cfg) (now cfg >>= evaluate))
      case sample of
        Right (Just t) | t < end -> start
                       | otherwise -> pure (Left Deadline)
        _ -> pure (Left ClockFailure)
  where
    start = mask $ \restore -> do
      first <- case (selected,def) of
        (Just binding,Product spec) -> C.boundProduct binding req client end spec decode args
        (Just binding,Display key _ ins) -> C.boundDisplay binding projection req client end key ins args decode
        (Nothing,Product spec) -> case req of
          Nothing -> C.prepareStep client end spec decode args
          Just required -> C.prepareChecked required client end spec decode args
        (Nothing,Display key _ ins) -> C.prepareDisplay projection req client end key ins args decode
      identity <- newUnique
      version <- C.pinStep first >>= evaluate
      let summary = case selected of
            Nothing -> Nothing
            Just (C.Selection _ _ info _) -> Just info
          initial = Choice (RoundId identity 0) 0 (Just version) summary
      owner <- Interaction <$> newMVar (Cursor initial first)
      (Right <$> restore (use owner)) `finally` retire first

advance :: Cursor s a -> IO (Cursor s a)
advance old@(Cursor (Choice (RoundId identity n) _ _ _) parent) = do
  delivery <- C.peekNext parent
  case delivery of
    Nothing -> pure old
    Just k -> do
      let child = C.nextStep k
          summary@(Offer key desc rev fields) = C.offer k
      _ <- evaluate (force (key,desc,rev,fields))
      version <- evaluate (force (C.stepEpoch child))
      let choice = Choice (RoundId identity (n+1)) 0 version (Just summary)
      evaluate (Cursor choice child)

withCursor :: Interaction s a -> (Bool -> Bool -> Choice -> C.Step s a -> IO b) -> IO b
withCursor (Interaction cell) use = modifyMVarMasked cell $ \prior -> do
  current@(Cursor (Choice rid _ version summary) step) <- advance prior
  (open,running,attempt) <- C.stepAuthority step
  value <- use open running (Choice rid attempt version summary) step
  pure (current,value)

-- Seal independently of cursor readers. Each local abandonment waits only
-- for the short endpoint gate. The delivery chain has at most three edges.
retire :: C.Step s a -> IO ()
retire step = do
  C.sealStep step
  let close pending = do
        closed <- uninterruptibleMask_ (C.abandonStep pending)
        if closed then pure () else do
          next <- C.peekNext pending
          maybe (pure ()) (close . C.nextStep) next
  close step

phaseOf :: C.Step s a -> IO History
phaseOf step = do
  view <- C.stepObserver step
  Just h <- C.callHistory view
  pure h

available :: Choice -> Phase -> Bool
available token Fresh = generation token==0
available token (Awaiting n) = generation token==n
available _ _ = False

snapshot :: Interaction s a -> IO (Snapshot a)
snapshot owner = fst <$> snapshotAndWatch owner

snapshotAndWatch :: Interaction s a -> IO (Snapshot a,Watch a)
snapshotAndWatch owner = withCursor owner $ \open running choice@(Choice rid _ _ _) step -> do
  view <- C.stepObserver step
  saved <- evaluate (Watch rid view)
  Observation _ h@(History _ p _) result <- observe saved
  let state = case result of
        Settled outcome -> Ended outcome
        _ | not running && open && available choice p -> Offered choice
          | not running, Terminated reason <- p -> Ended (Failed reason Nothing)
          | otherwise -> Executing
  value <- evaluate (Snapshot h state)
  pure (value,saved)

authorize :: Interaction s a -> Choice -> IO (Maybe (Work s))
authorize owner approved = approved `seq` withCursor owner $ \open running token@(Choice _ attempt _ _) step -> do
  History _ p _ <- phaseOf step
  if open && not running && approved==token && available token p then do
    let run = do
          answer <- C.perform step
          evaluate $ case answer of
            C.Finished _ (Failed Busy _) -> Contended
            C.Finished _ (Failed AlreadyUsed _) -> Superseded
            C.Finished (History _ (Awaiting n) _) (Failed e _) | n==generation approved -> PreflightFailed (force e)
            _ -> Updated
        settle = do
          active <- C.releaseStep step
          if active then pure () else retire step
        tracked = mask $ \restore -> do
          won <- withCursor owner $ \alive claimed current op ->
            if alive && not claimed && current==approved then do
              History _ phase _ <- phaseOf op
              if available current phase then C.claimStep op attempt else pure False
            else pure False
          if won then restore run `finally` settle else pure Superseded
    Just . Work <$> newMVar tracked
  else pure Nothing

execute :: Work s -> IO Execution
execute (Work cell) = mask $ \restore -> do
  work <- tryTakeMVar cell
  maybe (pure Superseded) restore work

refuse :: Interaction s a -> Choice -> IO Refusal
refuse owner supplied = supplied `seq` withCursor owner $ \open running current step ->
  if not open || supplied/=current then pure NoLongerAvailable else if running then pure InProgress else do
    won <- C.refuseStep step
    pure (if won then RefusedLocally else NoLongerAvailable)

-- Share one supervisor per connection. Only selection and execution use the
-- serial lane. Decisions, observation callbacks and interaction exit do not.
type role Supervisor nominal
data Supervisor s = Supervisor !(Client s) !(MVar ())
newSupervisor :: Client s -> IO (Supervisor s)
newSupervisor client = Supervisor client <$> newMVar ()

data ReviewMode = LocalTerms | RemoteTerms deriving (Eq,Show)
data Consent = ApproveOnce | LimitMicros Int | DeclineHere | StopTrying deriving (Eq,Show)
data Turn a = Turn { offeredChoice :: !Choice, selectedTool :: !(Maybe Declaration),
                     priorAttempt :: !(Maybe Execution), retainedWatch :: !(Watch a) }
data Supervised a = NotStarted !ReviewFailure | Completed !History !(Outcome a)
                  | Halted !History !Cause deriving (Eq,Show)

-- The calling thread executes the grant synchronously. A caller that needs a
-- background operation forks the whole supervisor action and keeps its watch.
-- No worker survives the scope. No automatic replay, even after contention.
supervise :: Supervisor s -> Integer -> ReviewMode -> Request a ->
             (Turn a -> IO Consent) -> (Maybe Execution -> Watch a -> IO ()) ->
             IO (Supervised a)
supervise (Supervisor client gate) end mode req decide notify = do
  answer <- case mode of
    RemoteTerms -> reviewedVia serial client end req (\d -> drive (Just d) Nothing)
    LocalTerms -> do
      outcome <- withInteraction client end req (drive Nothing Nothing)
      pure $ case outcome of
        Left why -> Left (ReviewFailure why Nothing Nothing)
        Right x -> Right x
  case answer of
    Left why -> pure (NotStarted why)
    Right (Right done) -> pure done
    Right (Left (view,why)) -> do
      Observation _ h disposition <- observe view
      pure $ case disposition of
        Settled (Failed Abandoned _) -> Halted h why
        Settled result -> Completed h result
        -- The endpoint can close or fail while the application deliberates.
        Stopped terminal -> Halted h terminal
        _ -> Halted h why
  where
    serial :: IO x -> IO x
    serial action = withMVar gate (const action)
    drive decl prior owner = do
      (Snapshot h state,view) <- snapshotAndWatch owner
      let stop why = pure (Left (view,why))
          issue choice budget = do
            permit <- authorize owner choice
            case permit of
              Nothing -> stop AlreadyUsed
              Just work -> do
                result <- serial $ case budget of
                  Nothing -> Just <$> execute work
                  Just us -> timeout us (execute work)
                notify result view >>= evaluate
                case result of
                  Nothing -> stop Interrupted
                  Just Updated -> drive decl Nothing owner
                  Just Superseded -> stop AlreadyUsed
                  _ -> drive decl result owner
      case state of
        Ended outcome -> pure (Right (Completed h outcome))
        Executing -> stop Busy
        Offered choice -> do
          consent <- decide (Turn choice decl prior view)
          case consent of
            ApproveOnce -> issue choice Nothing
            LimitMicros us | us > 0 -> issue choice (Just us)
                           | otherwise -> stop InvalidInput
            StopTrying -> stop $ case prior of
              Just (PreflightFailed why) -> why
              Just Contended -> Busy
              _ -> Abandoned
            DeclineHere -> do
              decision <- refuse owner choice
              case decision of
                RefusedLocally -> (notify Nothing view >>= evaluate) >> drive decl Nothing owner
                _ -> stop AlreadyUsed
