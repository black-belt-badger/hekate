-- Contracts and transport envelopes common to callers and publishers.
module Hekate.Shared
  ( Revision(..), Binding(..), Definition, structured, display
  , VendorKey, vendorKey, deadlineAfter, Frame(..), Response(..), Exchange
  ) where

import Hekate.Clock (deadlineAfter)
import Hekate.Contract (Revision(..))
import Hekate.Definition (Definition, structured, display)
import Hekate.Wire (Binding(..), VendorKey, vendorKey, Frame(..), Response(..), Exchange)
