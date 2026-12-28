module Hekate.Output (serialized) where

import Control.Concurrent.MVar
import Control.Exception (mask,try,SomeException,throwIO)

-- All producers take this gate. A failed write permanently closes it before
-- any waiter can enter. The original exception is propagated after release.
serialized :: MVar Bool -> IO () -> IO ()
serialized writer action = mask $ \restore -> do
  outcome <- modifyMVar writer $ \healthy ->
    if not healthy then fail "writer closed" else do
      r <- try (restore action) :: IO (Either SomeException ())
      pure (either (const False) (const True) r,r)
  either throwIO pure outcome
