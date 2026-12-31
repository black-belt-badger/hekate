{-# LANGUAGE OverloadedStrings #-}
module OwnerResults (checkResults) where

import Control.Monad (foldM, unless, when)
import Data.Aeson (Value(Number))
import qualified Data.ByteString.Char8 as B
import qualified Data.Set as Set
import InstalledPeer (checkField, decodeReply, field)

type Case = (String, Int, String)

expected :: Set.Set Case
expected = Set.fromList
  [(profile, cap, scenario) | profile <- ["nov", "jul"], cap <- [1, 4], scenario <- scenarios]
  where
    scenarios = ["single", "double", "truncated", "truncatedThenInterrupt",
                 "noticeThenInterrupt", "distinct", "truncatedTwice", "truncatedFail"]

checkResults :: [B.ByteString] -> IO ()
checkResults rows = do
  seen <- foldM checkRow Set.empty rows
  let missing = Set.difference expected seen
  unless (Set.null missing) (fail ("missing owner cases: " ++ show (Set.toList missing)))
  where
    checkRow seen bytes = do
      obj <- decodeReply "owner result" bytes
      profile <- field obj "profile"
      cap <- field obj "cap"
      scenario <- field obj "scenario"
      let key = (profile, cap, scenario)
      unless (Set.member key expected) (fail ("unexpected owner case: " ++ show key))
      when (Set.member key seen) (fail ("duplicate owner case: " ++ show key))
      checkField obj "killed" (scenario /= "truncated")
      checkField obj "poolOpenAtReturn" True
      checkField obj "reservationHeld" False
      checkField obj "replies" (Number 0)
      pure (Set.insert key seen)
