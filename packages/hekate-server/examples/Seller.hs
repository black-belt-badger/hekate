{-# LANGUAGE OverloadedStrings #-}
module Main where
import SellerPolicy
import Data.IORef
import System.Environment (getArgs)
import System.IO
import Hekate.Shared
import Hekate.Shape
import qualified Hekate.Server as Server

main :: IO ()
main = do
  [mode] <- getArgs
  hSetBuffering stdout NoBuffering
  hits <- newIORef 0
  service <- if mode `elem` ["display-jul","display-nov"] then do
      let rev=if mode=="display-nov" then November2025 else July2026
      Right def <- pure (display "shop.hours" "Opening hours" noArguments)
      Right svc <- Server.publish rev Stdio 0 def Nothing (\() -> atomicModifyIORef' hits (\n -> (n+1, ())) >> pure (Server.Return ["open 9–5"]))
      pure svc
    else seller Stdio mode hits
  Server.serve service stdin stdout
  readIORef hits >>= hPutStrLn stderr . ("effects "++) . show
