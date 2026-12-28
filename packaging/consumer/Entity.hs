{-# LANGUAGE OverloadedStrings #-}
module Main where

import Control.Exception (throw, throwIO, try, SomeException, evaluate)
import Control.Monad (forM_, unless, when)
import qualified Data.ByteString as B
import Data.IORef
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8, encodeUtf8)
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape (textField)
import qualified Hekate.Server as Server

data Delivery = Raised | Deferred | Explicit | EagerUtf8 | LazyUtf8 | Raw deriving (Eq,Show)

main :: IO ()
main = forM_ [(November2025,200),(July2026,200),(November2025,404)] $ \(rev,code) ->
  forM_ [Raised,Deferred,Explicit,EagerUtf8,LazyUtf8,Raw] (run rev code)

run :: Revision -> Int -> Delivery -> IO ()
run rev code mode = do
  let fields = textField "mode"
  Right tool <- pure (display "assign" "assign" fields)
  Right req <- pure (readText "assign" fields "go")
  Right svc <- Server.publish rev Http 0 tool Nothing (const (pure (Server.Return ["accepted"])))
  retained <- newIORef Nothing
  released <- newIORef (0::Int)
  let fault = userError "response decoder failed"
      octets = B.singleton 255
      decoded = encodeUtf8 (T.strip (decodeUtf8 octets))
      body = case mode of
        Raised -> throwIO fault
        Deferred -> pure (Right (throw fault))
        Explicit -> pure (Left ReadFailure)
        Raw -> pure (Right octets)
        EagerUtf8 -> Right <$> evaluate decoded
        LazyUtf8 -> pure (Right decoded)
      acquire _ f@(Frame _ b) = do
        when (code == 404 && B.isInfixOf "tools/call" b) (Server.expireSession svc)
        Response c h msg <- Server.exchange svc f
        if B.isInfixOf "tools/call" b then do
          unless (c == code) (fail "unexpected server response")
          pure (Incoming c h body (modifyIORef' released (+1)))
          else pure (Incoming c h (pure (Right msg)) (pure ()))
  link <- httpConnection rev acquire (pure ()) (pure ())
  ((),Clean) <- withClient (defaults rev Http (pure 0)) link $ \client -> do
    s <- newSupervisor client
    let ask t = writeIORef retained (Just (retainedWatch t)) >> pure ApproveOnce
    result <- try @SomeException (supervise s 10000 RemoteTerms req ask (\_ _ -> pure ()))
    Just view <- readIORef retained
    Observation _ (History _ phase rows) disp <- observe view
    [r] <- pure (filter ((==Invoke) . purpose) rows)
    n <- readIORef released
    unless (n == 1 && exchangeRelease r == Just Released) (fail "release")
    next <- withReviewed client 10000 req (\_ _ -> pure ())
    let after = case next of
          Left (ReviewFailure why _ _) -> Just why
          Right () -> Nothing
        expected | code == 404 = SessionExpired
                 | mode == Raw = Uncorrelated
                 | otherwise = BodyLost
        problem = if code == 404 && mode /= Raw then Just BodyLost else Nothing
        repair = if code == 404 then Just Recovered else Nothing
    case result of
      Left err -> fail (show err)
      Right _ -> pure ()
    unless (phase == Terminated expected && status r == Just code && cause r == Just expected &&
            bodyIssue r == problem && recovery r == repair && after == Nothing &&
            disp == Settled (Failed expected Nothing)) (fail (show (mode,rows,disp,after)))
    print (rev,code,mode,phase,bodyIssue r,recovery r,n)
  pure ()
