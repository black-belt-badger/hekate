{-# LANGUAGE OverloadedStrings #-}
module Main where

import Data.IORef
import qualified Data.ByteString.Lazy.Char8 as B
import Data.Aeson (encode)
import Data.List (sort)
import Hekate
import Hekate.Shape (textField)
import qualified Hekate.Host as H
import System.IO

main :: IO ()
main = do
  hSetBuffering stdout NoBuffering
  effects <- newIORef []
  Right def <- pure (display "review" "record the command" (textField "step"))
  Right service <- H.publish November2025 Stdio 0 def Nothing $ \step -> do
    atomicModifyIORef' effects (\xs -> (step:xs,()))
    pure (H.Return [step])
  H.serve service stdin stdout
  readIORef effects >>= B.hPutStrLn stderr . encode . sort
