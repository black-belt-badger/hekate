module HeapDelta (liveDelta) where

import Data.Word (Word64)

liveDelta :: Word64 -> Word64 -> Integer
liveDelta start sample = toInteger sample - toInteger start
