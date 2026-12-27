{-# LANGUAGE OverloadedStrings #-}
module Main where
import SellerPolicy
import Data.IORef
import System.Environment (getArgs)
import System.IO
import Hekate
import Hekate.Shape
import qualified Hekate.Host as H

main :: IO ()
main = do
  [mode] <- getArgs
  hSetBuffering stdout NoBuffering
  hits <- newIORef 0
  service <- if mode `elem` ["display-jul","display-nov"] then do
      let rev=if mode=="display-nov" then November2025 else July2026
      Right def <- pure (display "shop.hours" "Opening hours" noArguments)
      Right svc <- H.publish rev Stdio 0 def Nothing (\() -> modifyIORef' hits (+1) >> pure (H.Return ["open 9–5"]))
      pure svc
    else seller Stdio mode hits
  H.serve service stdin stdout
  readIORef hits >>= hPutStrLn stderr . ("effects "++) . show
