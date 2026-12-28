{-# LANGUAGE OverloadedStrings #-}
module Main where

import Hekate.Shape (noArguments)
import Hekate.Shared

main :: IO ()
main = do
  Right contract <- pure (structured "record" "An empty product" noArguments noArguments)
  contract `seq` pure ()
