module Case (runCase) where

import System.IO (hFlush, hPutStrLn, stderr, stdout)

runCase :: String -> IO () -> IO ()
runCase name action = do
  hFlush stdout
  hPutStrLn stderr ("CASE installed/" ++ name)
  action
