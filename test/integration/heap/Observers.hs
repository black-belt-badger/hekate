{-# LANGUAGE OverloadedStrings #-}
module Main where
import Control.Monad (forM,unless,forM_)
import qualified Data.ByteString as B
import Data.IORef
import qualified Data.Text as T
import qualified Author
import Consumer
import Hekate.Client.Engine
import Hekate.Contract
import qualified Hekate.Server.Engine as S
import System.Mem (performMajorGC)
import GHC.Stats
import System.Environment (getArgs)
import Data.Word (Word64)

data Held = Result !(Once Integer) | Whole !(Call Integer) | ReadOnly !(IO (Maybe (Once Integer))) | WithTicket !Ticket !(Once Integer)
{-# NOINLINE observe #-}
observe :: Held -> IO (Maybe (Once Integer))
observe (Result row) = pure (Just row)
observe (Whole call) = pollResult (observer call)
observe (ReadOnly action) = action
observe (WithTicket ticket row) = awaitCompletion ticket >> pure (Just row)

live :: IO Word64
live = performMajorGC >> (gcdetails_live_bytes . gc <$> getRTSStats)
main :: IO ()
main = do
  [kind] <- getArgs
  Right spec <- pure quote
  Right n <- pure (portable 3)
  count <- newIORef 0
  service <- Author.service July2026 Http 0 "Region" count
  startBytes <- live
  observers <- forM [1..48::Int] $ \i -> do
    -- A connection-local read buffer, used for dispatch only. No raw reply points into it.
    buf <- newIORef $! B.replicate (1000000+i) (fromIntegral i)
    let send _ frame = do
          b <- readIORef buf
          unless (B.last b==fromIntegral i) (fail "buffer")
          S.exchange service frame
    link <- connection July2026 Http send (pure ()) (pure ())
    let regionSlice = T.take 5 ("north" <> T.replicate (1000000+i) "q")
    call <- prepareCall (defaults July2026 Http (pure 0)) link 3000 spec pln (Basket regionSlice n)
    (value,Clean) <- execute call
    pure $! case kind of
      "call" -> Whole call
      "read" -> ReadOnly (pollResult (observer call))
      "ticket" -> WithTicket (completion link) value
      "once" -> Result value
      _ -> error "unknown mode"
  observed <- live
  forM_ observers $ \readBack -> do
    Just (Finished _ (Accepted 750 _)) <- observe readBack
    pure ()
  unless (observed < startBytes + 5000000) (fail "completed handle retains dispatcher")
  after <- live
  print (kind,startBytes,observed,after)
