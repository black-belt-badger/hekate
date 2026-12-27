{-# LANGUAGE OverloadedStrings #-}
module SellerPolicy (seller, sellerWithClock) where
import Data.Aeson (object,(.=))
import Data.IORef
import qualified Data.Text as T
import Hekate.Shared
import Hekate.Shape
import qualified Hekate.Server as Server

seller :: Binding -> String -> IORef Int -> IO Server.Service
seller = sellerWithClock (deadlineAfter 0) 60000

sellerWithClock :: IO Integer -> Integer -> Binding -> String -> IORef Int -> IO Server.Service
sellerWithClock clock lease binding mode effects = do
  if lease<=0 then fail "invalid reservation lifetime" else pure ()
  let get = either (fail . show) pure
  -- The seller has its own field order and independently checks the exact request.
  inputs <- get (combine (numberField "units") (textField "region"))
  outputs <- get (combine (numberField "cents") (textField "currency"))
  def <- get (structured "shop.quote" "Total for the reviewed quantity" inputs outputs)
  key <- get (vendorKey "org.example/quote")
  pending <- newIORef (0::Integer,[])
  let terms = object ["currency".=T.pack "PLN","unit".=T.pack "item","minorUnits".=(250::Int),"revision".=T.pack "v1"]
      valid agreement (count,place) = integer count>0 && not (T.null (T.strip place)) &&
        agreement==object ["terms".=terms,"total".=(250*integer count),"units".=integer count,"region".=place]
      rounds :: Int
      rounds = case mode of "initial" -> 0; "single" -> 1; "triple" -> 3; _ -> 2
      respond state order@(n,_) = do
        now <- clock
        decision <- atomicModifyIORef' pending $ \(seqNo,old) ->
          let live=filter (\(_,_,_,expiry) -> now < expiry) old
              ask prior depth =
                let token="review-" <> T.pack (show (seqNo+1))
                in ((seqNo+1,(token,order,depth,now+lease):prior),Just (Server.AskAgain token))
              denied why=((seqNo,live),Just (Server.Finish (Server.Refuse why)))
          in case state of
            Nothing | mode=="refusal" -> denied "out of stock"
                    | rounds==0 -> ((seqNo,live),Nothing)
                    | length live>=16 -> denied "capacity"
                    | otherwise -> ask live 1
            Just token -> case [d | (k,entry,d,_) <- live,k==token,entry==order] of
              [depth] -> let rest=filter (\(k,_,_,_) -> k/=token) live
                         in if depth<rounds then ask rest (depth+1) else ((seqNo,rest),Nothing)
              _ -> denied "expired or mismatched order"
        case decision of
          Just reply -> pure reply
          Nothing -> do
            let delta=case mode of "extra" -> 1; "short" -> -1; _ -> 0
            case portable (250*integer n+delta) of
              Left why -> pure (Server.Finish (Server.Refuse why))
              Right amount -> do
                atomicModifyIORef' effects (\i -> (i+1,()))
                pure (Server.Finish (Server.Return (amount,if mode=="currency" then "USD" else "PLN")))
  Server.publishChecked key terms valid binding 0 def Nothing respond >>= get
