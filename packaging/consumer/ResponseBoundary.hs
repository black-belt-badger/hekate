{-# LANGUAGE OverloadedStrings #-}
module Main where

-- A consumer of the installed API. No internal library imports.
-- One successful assignment, a failed read, or a session expired by the peer.
import Control.Exception
import Control.Monad
import Data.IORef
import qualified Data.ByteString as B
import Data.Text.Encoding
import Data.Text.Encoding.Error (UnicodeException)
import Data.Aeson (object, Value(String), (.=))
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape (noArguments)
import qualified Hekate.Client as Client
import qualified Hekate.Server as Server

data Mode = Normal | DecodeBody | DecodeField | DecodeSpine | StrictField | IssueClock | ReceiptClock
          | Reply | ReplyBody | ReplyField | ReplyName | ReplyStrict | ReplyClock | ReplyCaught | ReplyCancelled
          deriving (Eq,Show,Enum,Bounded,Ord)
data Exit = Returned | DecodeFailed | ClockFailed | Cancelled deriving (Show,Eq)
data Clock = Clock deriving Show
instance Exception Clock
classify :: Either SomeException a -> Exit
classify (Right _) = Returned
classify (Left e)
  | Just (_ :: UnicodeException) <- fromException e = DecodeFailed
  | Just Clock <- fromException e = ClockFailed
  | Just ThreadKilled <- fromException e = Cancelled
  | otherwise = error (displayException e)
main :: IO ()
main = forM_ [November2025,July2026] $ \rev -> forM_ [minBound..maxBound] $ \mode ->
  when (rev == November2025 || mode < Reply) $
    forM_ (if rev == November2025 && mode < StrictField then [False,True] else [False]) (run rev mode)

run :: Revision -> Mode -> Bool -> IO ()
run rev mode expired = do
  Right def <- pure (display "hello" "hello" noArguments)
  Right req <- pure (readText "hello" noArguments ())
  Right svc <- Server.publish rev Http 0 def Nothing (const (pure (Server.Return ["accepted"])))
  let field = decodeUtf8 (B.singleton 255)
      invalid = [("X-Memo",field)]
      parentFields hs = case mode of
        DecodeField -> invalid
        DecodeSpine -> ("X-First","ok") : throw (userError "field tail")
        _ -> hs
      unreadable = pure (Right (encodeUtf8 field))
  released <- newIORef (0::Int)
  postReleaseCount <- newIORef (0::Int)
  nextClock <- newIORef False
  retained <- newIORef Nothing
  sent <- newIORef (0::Int)
  let clock = do
        bad <- atomicModifyIORef' nextClock (False,)
        when bad (throwIO Clock)
        pure 0
      barrier p = when (mode==IssueClock && p==Invoke) (writeIORef nextClock True)
      sendControl _ = do
        modifyIORef' sent (+1)
        when (mode == ReplyStrict) (void (evaluate field))
        let h = case mode of
              ReplyField -> invalid
              ReplyName -> [(field,"value")]
              _ -> [("X-Ack","ok")]
            ack = if mode==ReplyBody then unreadable else pure (Right B.empty)
        pure (ControlPost 202 h ack (modifyIORef' postReleaseCount (+1)))
      acquire _ f@(Frame _ b) = do
        let business = B.isInfixOf "tools/call" b
        when (expired && business) (Server.expireSession svc)
        Response c h msg <- Server.exchange svc f
        when (business && mode == StrictField) (void (evaluate field))
        let done = pure (Right msg)
            release = modifyIORef' released (+1)
            reply = object ["jsonrpc" .= String "2.0","id" .= (3::Int),"result" .= object []]
            interactive respond = do
              when (mode `elem` [ReplyClock,ReplyCaught]) (writeIORef nextClock True)
              when (mode==ReplyCancelled) (throwIO ThreadKilled)
              if mode == ReplyCaught then respond reply `catch` (\Clock -> pure ())
                else respond reply
              done
            body = case mode of
              DecodeBody -> unreadable
              ReceiptClock -> writeIORef nextClock True >> done
              _ -> done
        pure $ if not business then Incoming c h done (pure ())
          else if mode>=Reply then Interactive c h interactive sendControl release
          else Incoming c (parentFields h) body release
  link <- httpConnection rev acquire (pure ()) (pure ())
  let config = (defaults rev Http clock){Client.beforeIssue=barrier}
  (record,Clean) <- withClient config link $ \client -> do
    s <- newSupervisor client
    let ask t = writeIORef retained (Just (retainedWatch t)) >> pure ApproveOnce
    result <- try @SomeException (supervise s 10000 RemoteTerms req ask (\_ _ -> pure ()))
    Just view <- readIORef retained
    let inspect = try @SomeException $ do
          Observation _ (History _ phase rows) disp <- observe view
          let info = [(status r,cause r,bodyIssue r,recovery r, exchangeRelease r, [(postIssued c,postStatus c,postCause c,postAbort c,postRelease c) | c <- controls r]) | r <- rows, purpose r==Invoke]
              label = case disp of
                Settled (Accepted _ _) -> "Accepted"
                Settled (Failed c _) -> "Failed "++show c
                Stopped c -> "Stopped "++show c
                _ -> error "unexpected disposition"
          unless (length (filter ((==Recover) . purpose) rows) == fromEnum expired)
            (fail "repair count")
          pure (phase,label,info)
    observation <- inspect
    nr <- readIORef released
    np <- readIORef postReleaseCount
    ns <- readIORef sent
    next <- withReviewed client 10000 req (\_ _ -> pure ())
    later <- inspect
    let after = either (\(ReviewFailure c _ _) -> show c) (const "usable") next
        clockFault = mode `elem` [IssueClock,ReceiptClock,ReplyClock,ReplyCaught]
        aborted = clockFault || mode == ReplyCancelled
        issued = mode `elem` [Reply,ReplyBody,ReplyField,ReplyName,ReplyStrict]
        lost = mode `elem` [DecodeBody,DecodeField,DecodeSpine,ReplyBody,ReplyField,ReplyName]
        child | issued && mode == ReplyStrict =
                  [(True,Nothing,Just TransportLost,Nothing,Nothing)]
              | issued = [(True,Just 202,if lost then Just BodyLost else Nothing,Nothing,Just Released)]
              | mode `elem` [ReplyClock,ReplyCaught] = [(False,Nothing,Nothing,Just ClockFailure,Nothing)]
              | otherwise = []
        why | expired = Just SessionExpired
            | clockFault = Just ClockFailure
            | mode == ReplyCancelled = Just Interrupted
            | mode `elem` [StrictField,ReplyStrict] = Just TransportLost
            | lost = Just BodyLost
            | otherwise = Nothing
        expectedExit | clockFault = ClockFailed
                     | mode == ReplyCancelled = Cancelled
                     | otherwise = Returned
        text = maybe "Accepted" (\e -> (if aborted then "Stopped " else "Failed ") ++ show e) why
        issue | aborted = why
              | expired && lost = Just BodyLost
              | otherwise = Nothing
        info | mode == IssueClock = []
             | mode == StrictField = [(Nothing,why,Nothing,Nothing,Nothing,[])]
             | otherwise = [(Just (if expired then 404 else 200),why,issue,
                             if expired then Just Recovered else Nothing,Just Released,child)]
        expected = (maybe Complete Terminated why,text,info)
    forM_ [observation,later] $ \seen -> do
      actual <- either throwIO pure seen
      unless (actual == expected) (fail (show (mode,actual,expected)))
    unless (classify result == expectedExit && after == "usable" &&
            nr == fromEnum (mode `notElem` [IssueClock,StrictField]) && ns == fromEnum issued &&
            np == fromEnum (issued && mode /= ReplyStrict)) (fail (show (mode,nr,np,ns,after)))
    pure (rev,mode,expired,classify result,expected,nr,np,after)
  print record
