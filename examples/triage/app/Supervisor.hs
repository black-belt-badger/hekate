module Supervisor (drive, pair, Decision(..), Result(..), event, inform) where

import Control.Concurrent (forkFinally, killThread, newEmptyMVar, putMVar, readMVar)
import Control.Exception (SomeException, mask, try, throwIO)
import Data.Aeson (Value, encode, object, (.=))
import qualified Data.ByteString.Char8 as B
import qualified Data.ByteString.Lazy as L
import Data.Text (Text)
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import System.IO (hIsTerminalDevice, stdout)
import Control.Monad (unless, when)
import Data.IORef (newIORef, atomicModifyIORef')

data Decision = Allow | Deny
data Result a = Answer a | PeerRefusal Value | Failure Cause Evidence

event :: Value -> IO ()
event value = do
  terminal <- hIsTerminalDevice stdout
  unless terminal (B.putStrLn (L.toStrict (encode value)))

inform :: String -> IO ()
inform msg = do
  terminal <- hIsTerminalDevice stdout
  when terminal (putStrLn msg)

-- Join on normal and exceptional exits. Neither the grant nor the
-- connection is reused by an orphaned worker.
pair :: IO a -> IO b -> IO (a,b)
pair left right = mask $ \restore -> do
  finished <- newEmptyMVar
  tid <- forkFinally (restore left) (putMVar finished)
  outcome <- try @SomeException $ restore $ do
    b <- right
    a <- readMVar finished
    pure (a,b)
  case outcome of
    Right (a,b) -> do
      value <- either throwIO pure a
      pure (value,b)
    Left original -> do
      -- A later interruption can reach both throwTo and a blocked join.
      -- One helper sends the stop. Retry only the wait for its completion.
      joined <- newEmptyMVar
      _ <- forkFinally (killThread tid >> readMVar finished) (putMVar joined)
      let wait = do
            done <- try @SomeException (readMVar joined)
            case done of
              Left _ -> wait
              Right _ -> throwIO original
      wait

report :: Text -> Maybe Execution -> Watch a -> IO (RoundResult a, Evidence)
report stage ran view = do
  Observation ident journal@(History _ phase rows) result <- observe view
  let disposition = case result of
        PendingRound -> "pending" :: Text
        HandedOff _ -> "handoff"
        Stopped _ -> "stopped"
        Settled Accepted{} -> "accepted"
        Settled Refused{} -> "refused"
        Settled Failed{} -> "failed"
      evidenceForCall = effectEvidence journal
  event $ object ["step" .= stage, "round" .= roundIndex ident, "phase" .= show phase,
                  "execution" .= fmap show ran, "watch" .= disposition,
                  "evidence" .= show evidenceForCall, "methods" .= map methodName rows,
                  "receipts" .= [object ["purpose" .= show (purpose r), "id" .= requestId r,
                    "cause" .= fmap show (cause r), "evidence" .= show (evidence r),
                    "release" .= fmap show (exchangeRelease r)] | r <- rows]]
  pure (result,evidenceForCall)

-- Only reads use trusted local terms. One restored HTTP lookup may lead
-- to another human decision. Never replay a grant automatically.
drive :: Binding -> Supervisor s -> Integer -> ReviewMode -> Text -> Maybe Int ->
         (Turn a -> IO Decision) -> Request a -> IO (Result a)
drive binding manager end mode stage budget decide req = do
  retried <- newIORef False
  let ask turn = do
        permission <- decide turn
        pure $ case permission of
          Deny -> DeclineHere
          Allow -> maybe ApproveOnce LimitMicros budget
      choose turn = case priorAttempt turn of
        Nothing -> ask turn
        Just (PreflightFailed TransportLost) | binding == Http -> do
          used <- atomicModifyIORef' retried (\old -> (True,old))
          if used then pure StopTrying else do
            inform "Lookup lost. A new review is required."
            event $ object ["renewedReview" .= generation (offeredChoice turn)]
            ask turn
        _ -> pure StopTrying
      logStep ran view = report stage ran view >> pure ()
  answer <- supervise manager end mode req choose logStep
  case answer of
    NotStarted (ReviewFailure why attempts _) -> do
      event $ object ["preparation" .= stage, "reason" .= show why,
                      "methods" .= [methodName r | History _ _ rs <- maybe [] pure attempts, r <- rs]]
      pure (Failure why NotIssued)
    Completed _ (Accepted value _) -> pure (Answer value)
    Completed _ (Refused body) -> pure (PeerRefusal body)
    Completed h (Failed why _) -> pure (Failure why (effectEvidence h))
    Halted h why -> pure (Failure why (effectEvidence h))
