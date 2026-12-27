{-# LANGUAGE OverloadedStrings #-}
module Hekate.Framing (readFrame, readFrameUpTo, writeFrame) where

import Control.Concurrent (threadDelay)
import Control.Monad (when)
import qualified Data.ByteString as B
import Data.IORef
import System.IO (Handle, hFlush)
import Hekate.Wire (maxFrame)

-- Retain at most one bounded frame and a single 4 KiB input chunk.
readFrame :: Handle -> IO (IO (Maybe B.ByteString))
readFrame = readFrameUpTo maxFrame

readFrameUpTo :: Int -> Handle -> IO (IO (Maybe B.ByteString))
readFrameUpTo limit h = do
  buffer <- newIORef B.empty
  let next n chunks chunk = do
        let (prefix,rest) = B.break (==10) chunk
            size = n + B.length prefix
        when (size > limit) (fail "frame limit")
        if B.null rest then do
          more <- B.hGetSome h 4096
          if B.null more then if size == 0 then pure Nothing else fail "partial frame"
          else next size (prefix:chunks) more
        else do
          writeIORef buffer (B.tail rest)
          pure (Just (B.concat (reverse (prefix:chunks))))
  pure (readIORef buffer >>= next 0 [])

writeFrame :: Handle -> B.ByteString -> IO ()
writeFrame h b = pump (b <> "\n")
  where
    pump rest = do
      left <- B.hPutNonBlocking h rest
      if B.null left then hFlush h else threadDelay 1000 >> pump left
