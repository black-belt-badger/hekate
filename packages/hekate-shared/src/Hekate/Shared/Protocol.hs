{-# LANGUAGE GADTs, PatternSynonyms #-}
-- Engine support. Definitions can be inspected, but only the validators
-- in Hekate.Shared can create one. No engine state crosses this boundary.
module Hekate.Shared.Protocol
  ( pattern Product, pattern Display, Tool, name, description, input, output
  , fields, unpack, vendorText
  , Eligibility(..), eligibility, ignoreMirrors, compilePlan, headers, matches
  , encodeHeader, decodeHeader
  , Headers, date, field, get, insert, bytes, header, identity, meta, addMeta, rpc
  , applicationKey, validId, cleanRequest, validPing, pong, validRequestMeta
  , validClientFields, cancellation, guardIO
  , maxFrame, readFrame, writeFrame, serialized
  ) where

import Data.Text (Text)
import Hekate.Contract (Record, Tool, name, description, input, output, fields, unpack)
import qualified Hekate.Definition as D
import Hekate.Framing (readFrame, writeFrame)
import Hekate.Mirrors
import Hekate.Output (serialized)
import Hekate.Wire

pattern Product :: Tool i o -> D.Definition i o
pattern Product spec <- D.Product spec

pattern Display :: () => (o ~ [Text]) => Text -> Text -> Record i -> D.Definition i o
pattern Display key desc inputs <- D.Display key desc inputs
{-# COMPLETE Product, Display #-}

vendorText :: VendorKey -> Text
vendorText (VendorKey key) = key
