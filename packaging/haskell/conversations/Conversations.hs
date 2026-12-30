{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Concurrent.Async (concurrently)
import Control.Monad (foldM, forM_, unless)
import Data.Aeson (Key, Object, ToJSON(toJSON), Value(..), eitherDecodeStrict', object, (.=))
import qualified Data.Aeson.Encoding as Encoding
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy.Char8 as L
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.List (nub)
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8')
import System.Environment (getArgs)
import System.Exit (ExitCode(..), die)
import System.IO (Handle, hClose, hFlush, stdout)
import System.Timeout (timeout)
import System.Process (proc)
import Verification.Process.Interactive

data Frame = Frame Object (Maybe Object)

instance ToJSON Frame where
  toJSON (Frame req reply) = object (["request" .= req] ++ maybe [] (\r -> ["response" .= r]) reply)

require :: Bool -> String -> IO ()
require ok message = unless ok (fail message)

-- Keep the delimiter when present. A final unterminated frame must reach
-- the peer unchanged. A single pipe read may also contain several frames.
frameReader :: Handle -> IO (IO (Maybe B.ByteString))
frameReader handle = do
  pending <- newIORef B.empty
  let collect chunks bytes = case B.elemIndex 10 bytes of
        Just index -> do
          let (line, rest) = B.splitAt (index + 1) bytes
          writeIORef pending rest
          pure (Just (B.concat (reverse (line : chunks))))
        Nothing -> do
          let parts = if B.null bytes then chunks else bytes : chunks
          more <- B.hGetSome handle 4096
          if B.null more
            then writeIORef pending B.empty >> pure (if null parts then Nothing else Just (B.concat (reverse parts)))
            else collect parts more
  pure (readIORef pending >>= collect [])

relay :: Pipes -> Pipes -> IO [Frame]
relay buyer seller = do
  nextRequest <- frameReader (childOutput buyer)
  nextResponse <- frameReader (childOutput seller)
  let readObject bytes = either fail pure (eitherDecodeStrict' bytes)
      go frames = nextRequest >>= maybe (hClose (childInput seller) >> pure (reverse frames)) (forward frames)
      forward frames raw = do
        request <- readObject raw
        require (K.member "method" request) "missing request method"
        reply <- case K.lookup "id" request of
          Nothing -> do
            require (K.lookup "method" request == Just "notifications/initialized") "unexpected notification"
            B.hPut (childInput seller) raw
            pure Nothing
          Just ident -> do
            case ident of
              Array _ -> fail "invalid request ID: array"
              Object _ -> fail "invalid request ID: object"
              _ -> pure ()
            B.hPut (childInput seller) raw
            responseBytes <- nextResponse >>= maybe (fail "missing response frame") pure
            response <- readObject responseBytes
            require (K.lookup "id" response == Just ident) "response ID mismatch"
            B.hPut (childInput buyer) responseBytes
            pure (Just response)
        go (Frame request reply : frames)
  go []

diagnostics :: Handle -> IO T.Text
diagnostics handle = do
  bytes <- B.hGetContents handle
  either (fail . show) (pure . T.strip) (decodeUtf8' bytes)

field :: Object -> Key -> IO Value
field obj key = maybe (fail ("missing field " ++ show key)) pure (K.lookup key obj)

objectField :: Object -> Key -> IO Object
objectField obj key = do
  value <- field obj key
  case value of
    Object child -> pure child
    _ -> fail ("expected object " ++ show key)

check :: String -> T.Text -> T.Text -> [Frame] -> IO ()
check mode client seller frames = do
  let ids = [ident | Frame req _ <- frames, Just ident <- [K.lookup "id" req]]
      calls = [f | f@(Frame req _) <- frames, K.lookup "method" req == Just "tools/call"]
      effects = if mode `elem` ["decline","refusal"] then "effects 0" else "effects 1"
  require (length (nub ids) == length ids) "duplicate request ID"
  require (seller == effects) "unexpected seller effects"
  case mode of
    "display-nov" -> display 4 calls
    "display-jul" -> display 3 calls
    _ -> purchase calls
  where
    call (Frame req (Just reply)) = (,) <$> objectField req "params" <*> objectField reply "result"
    call _ = fail "missing tools/call reply"
    display count calls = do
      require (length frames == count && client == "displayed") "wrong display transcript"
      case calls of
        [f] -> do
          (params,result) <- call f
          require (K.lookup "arguments" params == Just (object [])) "display arguments"
          let content = toJSON [object ["type" .= String "text","text" .= String "open 9–5"]]
          require (not (K.member "structuredContent" result) && K.lookup "content" result == Just content) "display content"
        _ -> fail "expected one display call"
    purchase calls = do
      let rounds = case mode of
            "initial" -> 0
            "refusal" -> 0
            "single" -> 1
            "triple" -> 3
            _ -> 2
          final = case mode of
            "decline" -> "declined"
            "refusal" -> "seller refused"
            m | m `elem` ["extra","short","currency"] -> "reconcile"
            _ -> "confirmed 750"
          reviews = [T.pack ("review " ++ show n ++ " 750") | n <- [0..rounds]]
      require (length calls == rounds + 1 - fromEnum (mode == "decline") &&
               length frames == 1 + 2 * length calls) "wrong purchase frame count"
      require (T.lines (T.replace "\r\n" "\n" client) == reviews ++ [final]) "wrong buyer reviews or outcome"
      pairs <- mapM call calls
      _ <- foldM (checkRound rounds) [] (zip [0..] pairs)
      case (mode,reverse pairs) of
        ("decline",_) -> pure ()
        ("refusal",(_,r):_) -> require (K.lookup "isError" r == Just (Bool True)) "missing seller refusal"
        (_,(_,r):_) -> do
          let cents = case mode of { "extra" -> 751; "short" -> 749; _ -> 750 } :: Int
              currency = if mode == "currency" then "USD" else "PLN" :: T.Text
          require (K.lookup "structuredContent" r == Just (object ["cents" .= cents,"currency" .= currency])) "wrong receipt"
        _ -> fail "missing purchase call"
    checkRound rounds tokens (i,(params,result)) = do
      let args = ["region" .= String "north","units" .= (3::Int)]
          terms = object ["revision" .= String "v1","unit" .= String "item","minorUnits" .= (250::Int),"currency" .= String "PLN"]
          quote = object (args ++ ["total" .= (750::Int),"terms" .= terms])
      meta <- objectField params "_meta"
      require (K.lookup "org.example/quote" meta == Just quote && K.lookup "arguments" params == Just (object args)) "wrong quote or arguments"
      require (K.lookup "requestState" params == case tokens of { [] -> Nothing; t:_ -> Just t }) "wrong request state"
      if i >= rounds then pure tokens else do
        token <- field result "requestState"
        require (K.lookup "resultType" result == Just "input_required" && token `notElem` tokens) "invalid follow-up state"
        pure (token:tokens)

runMode :: FilePath -> FilePath -> String -> IO ()
runMode buyerPath sellerPath mode = do
  endOfFrames <- newEmptyMVar
  buyerExited <- newEmptyMVar
  sellerExited <- newEmptyMVar
  let runBuyer server = withChild 45000000 (proc buyerPath [mode]) $ \buyer ->
        concurrently (relay buyer server <* putMVar endOfFrames ()) (diagnostics (childError buyer))
      runSeller = withChild 45000000 (proc sellerPath [mode]) $ \server ->
        concurrently (runBuyer server <* putMVar buyerExited ()) (diagnostics (childError server))
      waitExit label signal = do
        result <- timeout 6000000 (takeMVar signal)
        require (result == Just ()) (mode ++ ": " ++ label ++ " exit timed out")
      -- Once the buyer closes stdout, bounded exit waits run in buyer/seller order.
      checkExitTimes = takeMVar endOfFrames >> waitExit "buyer" buyerExited >> waitExit "seller" sellerExited
  ((s,((c,(frames,client)),seller)),()) <- concurrently (runSeller <* putMVar sellerExited ()) checkExitTimes
  require (s == ExitSuccess && c == ExitSuccess) (show (mode,c,s,client,seller))
  -- The installed-runner audit identifies these JSON lines by their leading mode field.
  L.putStrLn (Encoding.encodingToLazyByteString (Encoding.pairs
    ("mode" .= mode <> "client" .= client <> "server" .= seller <> "frames" .= frames)))
  hFlush stdout
  check mode client seller frames

main :: IO ()
main = do
  args <- getArgs
  case args of
    [buyer,seller] -> forM_ modes (runMode buyer seller)
    _ -> die "usage: hekate-conversations BUYER SELLER"
  putStrLn "PASS eleven independent installed conversations"
  where modes = ["initial","single","exact","triple","extra","short","currency","refusal","decline","display-nov","display-jul"]
