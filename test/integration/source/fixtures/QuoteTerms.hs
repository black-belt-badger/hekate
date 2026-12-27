{-# LANGUAGE OverloadedStrings, DeriveAnyClass #-}
-- A private July application built only against the public package.
module QuoteTerms
  ( Terms(..), Purchase, Review, Consent, Order, Details(..), Decision(..), review, details
  , propose, consent, submit, refuse, watch, takeReview, withReview, publish, publishWith, publishWithClock, Mode(..)
  ) where
import Control.Exception (mask,mask_,onException)
import Control.Monad (void)
import Control.DeepSeq (NFData)
import Data.Aeson (Value,object,(.=))
import Data.IORef
import Data.Text (Text)
import qualified Data.Text as T
import GHC.Generics (Generic)
import Hekate.Contract
import Hekate.Client.Engine
import qualified Hekate.Server.Engine as S
import qualified Consumer as C

data Terms = Terms { termsRevision :: Text, unitName :: Text, unitPrice :: Portable, currencyCode :: Text }
  deriving (Show,Eq)
newtype Order = Order (IORef ()) deriving Eq
instance Show Order where show _ = "<local order>"
data Details = Details { order :: Maybe Order, epochAtReview :: !(Maybe Int), area :: Text, quantity :: Portable, terms :: Terms, total :: Portable
                       , generation :: !Int } deriving (Eq,Show)
data Review = Review !(IORef Bool) !Details
newtype Consent = Consent (IORef Bool)
data Purchase s = Purchase !Review !(Step s Integer)
data Decision = Rejected Cause | ReviewReady | Aborted History Cause | Reconcile History Value | Settled History (Outcome Integer)
review :: Purchase s -> Review
review (Purchase view _) = view
details :: Review -> Details
details (Review _ d) = d
consent :: Review -> Consent
consent (Review key _) = Consent key
watch :: Purchase s -> IO (Observer Integer)
watch (Purchase _ step) = stepObserver step

privateKey :: VendorKey
privateKey = either (error . show) id (vendorKey "org.example/quote")
declaration :: Terms -> Value
declaration t = object ["revision".=termsRevision t,"unit".=unitName t,
                        "minorUnits".=integer (unitPrice t),"currency".=currencyCode t]
agreement :: Details -> Value
agreement d = object ["terms".=declaration (terms d),"region".=area d,
                      "units".=integer (quantity d),"total".=integer (total d)]
checked :: Terms -> Text -> Portable -> Either Text Details
checked t place n
  | any (T.null . T.strip) [termsRevision t,unitName t,currencyCode t,place] = Left "blank contract field"
  | integer n <= 0 || integer (unitPrice t) < 0 = Left "invalid price or quantity"
  | otherwise = do
      due <- portable (integer n * integer (unitPrice t))
      pure (Details Nothing Nothing place n t due 0)

-- The application supplies a trusted price schedule. No transport call occurs
-- until the consumer explicitly approves this exact review.
propose :: Client s -> Integer -> Terms -> C.Basket -> IO (Either Text (Purchase s))
propose client end t basket = case (C.quote,checked t (C.region basket) (C.units basket)) of
  (Right spec,Right d) -> do
    let requirement = Requirement privateKey (declaration t) (agreement d)
        validate (C.Money cur amount)
          | cur/=currencyCode t || amount/=total d = Left "reconcile quoted order"
          | otherwise = Right (integer amount)
    step <- prepareChecked requirement client end spec validate basket
    key <- newIORef False
    identity <- Order <$> newIORef ()
    let displayed=d {order=Just identity,epochAtReview=stepEpoch step}
    pure (Right (Purchase (Review key displayed) step))
  (Left err,_) -> pure (Left err)
  (_,Left err) -> pure (Left err)

-- Consent grants one attempt. On proven non-issue we close the local
-- purchase. Any later attempt requires a new proposal and explicit consent.
submit :: Purchase s -> Consent -> IO Decision
submit (Purchase (Review key _) step) (Consent approved)
  | key /= approved = pure (Rejected OfferChanged)
  | otherwise = mask $ \restore -> do
      used <- atomicModifyIORef' key (\old -> (True,old))
      if used then pure (Rejected AlreadyUsed) else do
        result <- restore (perform step) `onException` void (abandonStep step)
        case result of
          NeedsInput _ -> pure ReviewReady
          Finished _ value@(Failed e _) | e `elem` [Busy,TransportLost,ClosedScope,ReconnectRequired] -> do
            ended <- abandonStep step
            view <- stepObserver step
            Just h <- callHistory view
            if ended then pure (Aborted h e)
              else pure (Settled h value)
          Finished h (Failed (Domain "reconcile quoted order") (Just raw)) -> pure (Reconcile h raw)
          Finished h outcome -> pure (Settled h outcome)

refuse :: Purchase s -> IO Decision
refuse (Purchase (Review key _) step) = mask_ $ do
  used <- atomicModifyIORef' key (\old -> (True,old))
  if used then pure (Rejected AlreadyUsed) else do
    closed <- refuseStep step
    pure (Rejected (if closed then Declined else AlreadyUsed))

successor :: Details -> Next s Integer -> IO (Purchase s)
successor prior k = do
  key <- newIORef False
  view <- nextObserver k
  pure $! Purchase (Review key (prior {generation=generationOf view})) (nextStep k)

-- For a short transfer to another owner use takeReview under masking.
-- Prefer withReview for an interruptible application callback.
takeReview :: Purchase s -> IO (Maybe (Purchase s))
takeReview (Purchase (Review _ prior) step) = mask_ $
  claimNext step >>= traverse (successor prior)

withReview :: Purchase s -> (Purchase s -> IO a) -> IO (Maybe a)
withReview (Purchase (Review _ prior) step) use = withNext step (\k -> successor prior k >>= use)

data Line = Line {units :: Portable, region :: Text} deriving (Generic,NFData)
data Total = Total {cents :: Portable, currency :: Text} deriving Generic
data Mode = Ask | Immediate | Adjust Integer | ChangeCurrency deriving Eq

publish :: Terms -> IORef Int -> IO S.Service
publish = publishWith Http Ask

publishWith :: Binding -> Mode -> Terms -> IORef Int -> IO S.Service
publishWith = publishWithClock (deadlineAfter 0) 60000

publishWithClock :: IO Integer -> Integer -> Binding -> Mode -> Terms -> IORef Int -> IO S.Service
publishWithClock clock lifetime binding mode t effects = do
  if lifetime<=0 then fail "nonpositive lifetime" else pure ()
  let get = either (fail . show) pure
  inputs <- get (record ["units","region"])
  outputs <- get (record ["cents","currency"])
  spec <- get (tool "shop.quote" "Total for the reviewed quantity" inputs outputs)
  reservations <- newIORef (0::Integer,[])
  let validate supplied (Line n place) = case checked t place n of
        Left _ -> False
        Right d -> supplied == agreement d
      handle state (Line n place) = case checked t place n of
        Left e -> pure (S.Refuse e)
        Right d -> case (mode,state) of
          (Immediate,Nothing) -> charge d
          _ -> do
            tick <- clock
            decision <- atomicModifyIORef' reservations $ \(seqNo,old) ->
              let live = filter (\(_,_,expiry) -> tick < expiry) old
                  token = "review-" <> T.pack (show (seqNo+1))
              in case state of
                Nothing | length live>=16 -> ((seqNo,live),Just (S.Refuse "capacity"))
                        | otherwise -> ((seqNo+1,(token,d,tick+lifetime):live),Just (S.AskAgain token))
                Just given | any (\(k,v,_) -> k==given && v==d) live ->
                                ((seqNo,filter (\(k,_,_) -> k/=given) live),Nothing)
                           | otherwise -> ((seqNo,live),Just (S.Refuse "unavailable order"))
            maybe (charge d) pure decision
      charge d = do
        let delta = case mode of Adjust x -> x; _ -> 0
            cur = if mode==ChangeCurrency then "different" else currencyCode t
        case portable (integer (total d)+delta) of
          Left e -> pure (S.Refuse e)
          Right amount -> do
            atomicModifyIORef' effects (\n -> (n+1,()))
            pure (S.Return (Total amount cur))
  S.prepareCheckedService privateKey (declaration t) validate binding 0 spec Nothing handle >>= get
