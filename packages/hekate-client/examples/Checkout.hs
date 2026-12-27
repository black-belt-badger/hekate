{-# LANGUAGE OverloadedStrings, RoleAnnotations #-}
-- Buyer policy. No import of the seller or the internal record codec.
module Checkout
  ( Basket(..), Review(..), OrderId, Approval(..), Resolution(..), Purchase, PurchaseView, preparePurchase, runPurchase, pollPurchase, purchaseId, orderRequest ) where
import Data.Aeson (Value,object,(.=))
import Data.Text (Text)
import qualified Data.Text as T
import Data.Unique (Unique,newUnique)
import Control.Concurrent.MVar
import Control.Exception (evaluate,mask,onException)
import Data.IORef
import Hekate.Shared
import Hekate.Client hiding (Settings(..))
import Hekate.Shape

data Basket = Basket !Text !Integer !Integer deriving (Eq,Show)
newtype OrderId = OrderId Unique deriving Eq
data Review = Review
  { order :: !OrderId, roundNumber :: !Int, contextVersion :: !(Maybe Int)
  , region :: !Text, quantity :: !Integer, unitPrice :: !Integer, total :: !Integer
  , currency :: !Text, unit :: !Text, tariff :: !Text } deriving Eq
data Approval = Approve | Reject
data Resolution
  = Unavailable !Cause
  | DeclinedByBuyer !History
  | FailedBeforeIssue !Cause !History
  | Uncertain !Cause !History
  | SellerRefused !History !Value
  | Confirmed !Integer !History
  | Reconcile !History !Cause !(Maybe Value)
  deriving Show

orderRequest :: Basket -> Either Text (Request Integer)
orderRequest (Basket place count price)
  | T.null (T.strip place) || count<=0 || price<0 = Left "invalid basket"
  | otherwise = do
      units <- portable count
      _ <- portable price
      _ <- portable (price*count)
      ins <- combine (textField "region") (numberField "units")
      outs <- combine (textField "currency") (numberField "cents")
      contract <- structured "shop.quote" "Total for the reviewed quantity" ins outs
      key <- vendorKey "org.example/quote"
      let terms = object ["revision".=T.pack "v1","unit".=T.pack "item","minorUnits".=price,"currency".=T.pack "PLN"]
          proof = object ["terms".=terms,"region".=place,"units".=count,"total".=(price*count)]
          verify (cur,amount)
            | cur=="PLN" && integer amount==price*count = Right (integer amount)
            | otherwise = Left "reconcile quoted order"
      requiring key terms proof (request contract (place,units) verify)


data Status = Starting | Following !(Watch Integer) | Done !Resolution
data PurchaseView = PurchaseView !OrderId !(IORef Status)
type role Purchase nominal
newtype Purchase s = Purchase (MVar ((Review -> IO Approval) -> IO Resolution,IO ()))

purchaseId :: PurchaseView -> OrderId
purchaseId (PurchaseView identity _) = identity

failure :: History -> Cause -> Maybe Value -> Resolution
failure h e raw = case effectEvidence h of
  NotIssued -> FailedBeforeIssue e h
  PossiblyIssued -> Uncertain e h
  Correlated -> Reconcile h e raw

classify :: History -> Outcome Integer -> Resolution
classify h (Accepted amount _) = Confirmed amount h
classify h (Refused raw) = SellerRefused h raw
classify h (Failed Declined _) = DeclinedByBuyer h
classify h (Failed why raw) = failure h why raw

pollPurchase :: PurchaseView -> IO (Maybe Resolution)
pollPurchase (PurchaseView _ ref) = do
  state <- readIORef ref
  case state of
    Starting -> pure Nothing
    Done answer -> pure (Just answer)
    Following v -> do
      Observation _ h@(History _ p _) result <- observe v
      case result of
        Settled out -> Just <$> evaluate (classify h out)
        Stopped why -> Just <$> evaluate (failure h why Nothing)
        _ | Terminated why <- p -> Just <$> evaluate (failure h why Nothing)
          | otherwise -> pure Nothing

runPurchase :: Purchase s -> (Review -> IO Approval) -> IO (Maybe Resolution)
runPurchase (Purchase cell) decide = mask $ \restore -> do
  action <- tryTakeMVar cell
  case action of
    Nothing -> pure Nothing
    Just (run,recover) -> Just <$> (restore (run decide) `onException` recover)

preparePurchase :: Client s -> Integer -> Basket -> IO (Purchase s,PurchaseView)
preparePurchase client end basket@(Basket place count price) = do
  identity <- OrderId <$> newUnique
  ref <- newIORef Starting
  let view = PurchaseView identity ref
      save r = do
        answer <- evaluate r
        atomicWriteIORef ref $! Done answer
        pure answer
      recover = do
        answer <- pollPurchase view
        _ <- save (maybe (Unavailable Interrupted) id answer)
        pure ()
      drive decide owner = do
        (Snapshot h state,v) <- snapshotAndWatch owner
        atomicWriteIORef ref $! Following v
        case state of
          Executing -> fail "checkout lost ownership of its worker"
          Ended out -> pure (Right (classify h out))
          Offered choice -> do
            let review = Review identity (generation choice) (choiceEpoch choice) place count price (count*price) "PLN" "item" "v1"
            answer <- decide $! review
            case answer of
              Reject -> refuse owner choice >> drive decide owner
              Approve -> do
                approved <- authorize owner choice
                case approved of
                  Nothing -> drive decide owner
                  Just job -> do
                    result <- execute job
                    case result of
                      Contended -> pure (Left (v,Busy))
                      PreflightFailed why -> pure (Left (v,why))
                      _ -> drive decide owner
      start decide = case orderRequest basket of
        Left why -> save (Unavailable (Domain why))
        Right req -> do
          result <- withInteraction client end req (drive decide)
          case result of
            Left why -> save (Unavailable why)
            Right (Right answer) -> save answer
            Right (Left (v,why)) -> do
              Observation _ final _ <- observe v
              save (failure final why Nothing)
  action <- newMVar (start,recover)
  pure (Purchase action,view)
