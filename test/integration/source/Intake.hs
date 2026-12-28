{-# LANGUAGE OverloadedStrings #-}
-- Test the actual decision at the queue boundary, without scheduler timing.
module Main where

import Control.Monad (unless, forM_)
import Data.Aeson (Value(..), decodeStrict', object, (.=))
import Data.IORef
import Data.Text (Text)
import Hekate.Contract (Revision(..), textField)
import qualified Hekate.Server.Engine as S
import Hekate.Wire (Binding(..), Frame(..), Response(..), bytes, field)

frame :: Maybe Int -> Text -> Value -> Frame
frame ident method params = Frame [] $ bytes $ object
  (["jsonrpc" .= String "2.0", "method" .= method, "params" .= params]
   ++ ["id" .= i | Just i <- [ident]])

call :: Int -> Frame
call n = frame (Just n) "tools/call" $ object
  ["name" .= String "review", "arguments" .= object ["step" .= String "work"]]

check :: Int -> Int -> Maybe Value -> IO Response -> IO ()
check ident status code action = do
  Response actual _ body <- action
  Just msg <- pure (decodeStrict' body)
  unless (actual == status && field "id" msg == Just (Number (fromIntegral ident)) &&
          (field "error" msg >>= field "code") == code &&
          (field "result" msg /= Nothing) == (code == Nothing)) (fail (show body))

main :: IO ()
main = forM_ [False,True] $ \readerFirst -> do
  effects <- newIORef (0 :: Int)
  Right svc <- S.buildDisplay Nothing November2025 Stdio 0 "review" "record"
    (textField "step") Nothing $ \_ step -> do
      modifyIORef' effects (+1)
      pure (S.Return [step])
  let start n = check n 200 Nothing $ S.exchange svc $ frame (Just n) "initialize" $ object
        ["protocolVersion" .= String "2025-11-25","capabilities" .= object [],
         "clientInfo" .= object ["name" .= String "probe","version" .= String "1"]]
      ready = do
        Response 202 _ "" <- S.exchange svc (frame Nothing "notifications/initialized" (object []))
        pure ()
      refused n = check n 409 (Just (Number (-32600)))
  S.Denied cold <- S.receiveCall svc (call 1)
  start 2
  S.Denied early <- S.receiveCall svc (call 3)
  if readerFirst then ready >> refused 3 early else refused 3 early >> ready
  check 1 400 (Just (Number (-32602))) cold
  S.Pending expired <- S.receiveCall svc (call 4)
  S.Pending replaced <- S.receiveCall svc (call 5)
  S.expireSession svc
  refused 4 (expired (fail "unexpected handler failure"))
  start 6
  ready
  refused 5 (replaced (fail "unexpected handler failure"))
  0 <- readIORef effects
  S.Pending current <- S.receiveCall svc (call 7)
  check 7 200 Nothing (current (fail "unexpected handler failure"))
  1 <- readIORef effects
  putStrLn $ "PASS regression intake " ++ if readerFirst then "reader first" else "reply first"
