{-# LANGUAGE OverloadedStrings #-}
module Main where

import Hekate.Client
import Hekate.Server
import Hekate.Shape (noArguments)
import Hekate.Shared

main :: IO ()
main = mapM_ run [November2025, July2026]
  where
    run rev = do
      Right contract <- pure (structured "record" "An empty product" noArguments noArguments)
      Right service <- publish rev Stdio 0 contract Nothing (\() -> pure (Return ()))
      link <- fixture (exchange service)
      end <- deadlineAfter 5000
      (Completed _ (Accepted () _), Clean) <- withClient (standardSettings rev Stdio) link $ \client -> do
        manager <- newSupervisor client
        supervise manager end LocalTerms (request contract () Right)
          (const (pure ApproveOnce)) (\_ _ -> pure ())
      pure ()
