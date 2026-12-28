{-# LANGUAGE GADTs, PatternSynonyms #-}
-- Service construction, dispatch and stdio intake.
module Hekate.Server
  ( Service, Reply(..), Decision(..), publish, publishInteractive, publishChecked
  , serve, exchange, onValidated, expireSession
  ) where

import Control.DeepSeq (NFData)
import Data.Aeson (Value)
import Data.Text (Text)
import System.IO (Handle)
import Hekate.Shared
import Hekate.Shared.Protocol (pattern Product, pattern Display, vendorText)
import qualified Hekate.Server.Engine as S
import qualified Hekate.Server.Stdio as D

data Service = Service !Revision !Binding !S.Service

data Reply o = Return o | Refuse Text
data Decision o = Finish (Reply o) | AskAgain Text

deliver :: Decision o -> S.Decision o
deliver (Finish (Return o)) = S.Return o
deliver (Finish (Refuse why)) = S.Refuse why
deliver (AskAgain state) = S.AskAgain state

publish :: NFData i => Revision -> Binding -> Int -> Definition i o -> Maybe (Text,Text)
        -> (i -> IO (Reply o)) -> IO (Either Text Service)
publish rev binding ttl def mirror handler =
  build rev binding ttl def mirror (\_ i -> Finish <$> handler i)

publishInteractive :: NFData i => Binding -> Int -> Definition i o -> Maybe (Text,Text)
                   -> (Maybe Text -> i -> IO (Decision o)) -> IO (Either Text Service)
publishInteractive = build July2026

build :: NFData i => Revision -> Binding -> Int -> Definition i o -> Maybe (Text,Text)
      -> (Maybe Text -> i -> IO (Decision o)) -> IO (Either Text Service)
build rev binding ttl def mirror handler = fmap (fmap (Service rev binding)) $ case def of
  Product spec -> S.prepare rev binding ttl spec mirror run
  Display key desc inputs -> S.buildDisplay Nothing rev binding ttl key desc inputs mirror run
  where run state i = deliver <$> handler state i

publishChecked :: NFData i => VendorKey -> Value -> (Value -> i -> Bool) -> Binding -> Int -> Definition i o ->
                  Maybe (Text,Text) -> (Maybe Text -> i -> IO (Decision o)) -> IO (Either Text Service)
publishChecked vendor terms check binding ttl def mirror handler =
  fmap (fmap (Service July2026 binding)) $ case def of
    Product spec -> S.prepareCheckedService vendor terms check binding ttl spec mirror run
    Display key desc inputs -> S.buildDisplay (Just (vendorText vendor,terms,check)) July2026 binding ttl key desc inputs mirror run
  where run state i = deliver <$> handler state i

exchange :: Service -> Exchange
exchange (Service _ _ svc) = S.exchange svc
onValidated :: Service -> IO () -> Exchange
onValidated (Service _ _ svc) = S.onValidated svc
expireSession :: Service -> IO ()
expireSession (Service _ _ svc) = S.expireSession svc
serve :: Service -> Handle -> Handle -> IO ()
serve (Service rev Stdio svc) input output = D.serveProfile rev input output svc
serve _ _ _ = fail "stdio requires a stdio service"
