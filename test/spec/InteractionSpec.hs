{-# LANGUAGE OverloadedStrings #-}
module InteractionSpec (spec) where

import Control.Monad (forM_, when)
import Data.IORef
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import qualified Hekate.Server as Server
import Hekate.Shape (noArguments)
import Test.Hspec

data Scenario = Rotate | LoseReply | FailDisposal deriving Eq

spec :: Spec
spec = forM_ [November2025, July2026] $ \rev -> describe (show rev) $ do
  it "invalidates approval on context rotation before dispatch" $
    exercise rev Rotate
  it "preserves possible issue without replay after a lost response" $
    exercise rev LoseReply
  it "retains a correlated result when disposal fails" $
    exercise rev FailDisposal

exercise :: Revision -> Scenario -> Expectation
exercise rev scenario = do
  calls <- newIORef (0 :: Int)
  ctx <- newContext
  Right tool <- pure (display "red" "Read red" noArguments)
  Right service <- Server.publish rev Stdio 0 tool Nothing $ \() -> do
    modifyIORef' calls (+ 1)
    pure (Server.Return ["#ff0000"])
  let dispatch _ frame = do
        reply <- Server.exchange service frame
        count <- readIORef calls
        when (scenario == LoseReply && count > 0) (fail "lost response")
        pure reply
      dispose = when (scenario == FailDisposal) (fail "failed disposal")
      approve _ = do
        readIORef calls `shouldReturn` 0
        when (scenario == Rotate) (rotate ctx)
        pure ApproveOnce
  link <- connection rev Stdio dispatch (pure ()) dispose
  Right query <- pure (readText "red" noArguments ())
  ((journal, result), cleanup) <- withClient (usingContext ctx (standardSettings rev Stdio)) link $ \client -> do
    manager <- newSupervisor client
    end <- deadlineAfter 5000
    Completed h answer <- supervise manager end RemoteTerms query approve (\_ _ -> pure ())
    pure (h, answer)
  final <- awaitCleanup cleanup
  let check expected classification = do
        readIORef calls `shouldReturn` expected
        effectEvidence journal `shouldBe` classification
  case (scenario, result, final) of
    (Rotate, Failed ContextChanged _, Clean) -> check 0 NotIssued
    (LoseReply, Failed TransportLost _, Clean) -> check 1 PossiblyIssued
    (FailDisposal, Accepted ["#ff0000"] _, DisposalFailed) -> check 1 Correlated
    _ -> expectationFailure (show (result, final))
