{-# LANGUAGE OverloadedStrings #-}
module Main where
import Control.Exception
import Control.Monad
import Data.IORef
import qualified Data.ByteString.Char8 as B
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape (noArguments)
import qualified Hekate.Client as Client
import qualified Hekate.Server as Server

data Site = BeforeSend | AcceptedInput | AfterTurn | AfterDecline | Release deriving (Show,Eq,Enum,Bounded)
data Style = Success | Eager | Deferred deriving (Show,Eq,Enum,Bounded)
data StatusFailure = StatusFailure deriving Show
instance Exception StatusFailure
decode :: Int -> ()
decode 0 = ()
decode _ = throw StatusFailure
main :: IO ()
main = forM_ [November2025,July2026] $ \rev -> forM_ [Stdio,Http] $ \via ->
  forM_ [minBound..maxBound] $ \site -> forM_ [minBound..maxBound] $ \style -> do
    events <- newIORef ([] :: [String])
    let note name = modifyIORef' events (++[name])
    resultCode <- newIORef (if style==Success then 0 else 1)
    let signal x = when (site==x) $ do
          note "checked"
          let acknowledgement = decode <$> readIORef resultCode
          if style==Eager then acknowledgement >>= evaluate else acknowledgement
    Right def <- pure (display "delivery" "Deliver on second turn when offered" noArguments)
    Right req <- pure (readText "delivery" noArguments ())
    let finish = note "delivered" >> pure (Server.Return ["accepted"])
        handleOrder Nothing () = note "ask" >> pure (Server.AskAgain "confirm")
        handleOrder (Just "confirm") () = Server.Finish <$> finish
        handleOrder _ () = fail "unrecognized state"
    Right service <- if rev==July2026 && site==AfterTurn
      then Server.publishInteractive via 0 def Nothing handleOrder
      else Server.publish rev via 0 def Nothing (const finish)
    let exchange _ f@(Frame _ raw) = do
          when ("tools/call" `B.isInfixOf` raw) (note "sent")
          Server.onValidated service (signal AcceptedInput) f
        cfg = (standardSettings rev via) { Client.beforeIssue = \p -> when (p==Invoke) (signal BeforeSend) }
    conn <- case via of
      Http -> httpConnection rev (\i f@(Frame _ raw) -> do
          Response code fields body <- exchange i f
          pure (Incoming code fields (pure (Right body)) (when ("tools/call" `B.isInfixOf` raw) (signal Release)))) (pure ()) (pure ())
      Stdio -> connection rev via exchange (pure ()) (pure ())
    verdict <- try @StatusFailure $ withClient cfg conn $ \client -> do
      mgr <- newSupervisor client
      end <- deadlineAfter 5000
      let decide _ = note "decide" >> pure (if site==AfterDecline then DeclineHere else ApproveOnce)
          notify _ _ = note "notify" >> signal (if site==AfterDecline then AfterDecline else AfterTurn)
      result <- supervise mgr end RemoteTerms req decide notify
      case result of
        Completed _ (Accepted ["accepted"] _) -> pure "success"
        Completed _ (Failed e _) -> pure (show e)
        other -> fail (show other)
    seen <- readIORef events
    let row = (rev,via,site,style,either (const "raised") fst verdict,either (const "closed") (show . snd) verdict,seen)
    when (site/=Release || via==Http) (print row)
