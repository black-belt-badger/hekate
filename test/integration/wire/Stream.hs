{-# LANGUAGE OverloadedStrings #-}
-- Bounded POST-response subset. Bytes are still fragmented when they reach
-- this parser. The fixture accepts CR, LF and CRLF, with no reconnect semantics.
module Stream (events,eventsWithPing,problem) where

import Control.Monad (when)
import Data.Aeson (Value(..),decodeStrict')
import qualified Data.ByteString as B
import qualified Data.ByteString.Base64 as Base64
import qualified Data.Text as T
import Data.Text.Encoding (encodeUtf8)
import System.IO (hPutStrLn,stderr)
import Hekate.Contract (Revision(..))
import Hekate.Wire (field,get,maxFrame,validPing,pong)

problem :: String -> IO a
problem kind = hPutStrLn stderr kind >> fail kind

events :: Revision -> Maybe Int -> IO (Maybe Value) -> IO B.ByteString
events rev rid packet = eventsWithPing rev rid packet (const (problem "SSE reverse request unsupported"))

eventsWithPing :: Revision -> Maybe Int -> IO (Maybe Value) -> (Value -> IO ()) -> IO B.ByteString
eventsWithPing rev rid packet respond = consume 0 [] 0 [] 0 False True False B.empty
  where
    -- Scan each new fragment only once. Keep the unfinished line reversed,
    -- materializing it once at CR or LF. Only the opening November
    -- event may use an ID and empty data for priming.
    consume !total parts !lineSize fields !eventSize hasId opening swallowLF chunk
      | B.null chunk = do
          when (total >= 4 * maxFrame) (problem "SSE stream budget")
          token <- packet
          case token of
            Just v | Just blob <- get "chunk" v,
                     Right more <- Base64.decode (encodeUtf8 blob), not (B.null more) -> do
              -- Only the prefix through terminal completion is chargeable.
              -- If the prefix is incomplete the next pull fails at the cap.
              let admitted = B.take (4 * maxFrame - total) more
              consume (total + B.length admitted) parts lineSize fields eventSize hasId opening swallowLF admitted
            Just v | get "end" v == Just True -> problem "SSE premature EOF"
            _ -> problem "bridge chunk error"
      | swallowLF && B.take 1 chunk == "\n" =
          consume total parts lineSize fields eventSize hasId opening False (B.drop 1 chunk)
      | otherwise = do
          let (piece,suffix) = B.break (\b -> b==10 || b==13) chunk
              n = lineSize + B.length piece
              pieces = if B.null piece then parts else piece:parts
          when (n > maxFrame + 10) (problem "SSE event budget")
          if B.null suffix then consume total pieces n fields eventSize hasId opening False B.empty else do
            let line = B.concat (reverse pieces)
                atStart = total - B.length suffix == B.length line
                clean = if atStart then maybe line id (B.stripPrefix "\xef\xbb\xbf" line) else line
                next fs size ident first = consume total [] 0 fs size ident first (B.take 1 suffix=="\r") (B.drop 1 suffix)
                reset = next [] 0 False False
            case B.stripPrefix "data:" clean of
              Just value -> do
                let fieldBytes = maybe value id (B.stripPrefix " " value)
                    size = eventSize + B.length fieldBytes + if null fields then 0 else 1
                when (size > maxFrame) (problem "SSE event budget")
                next (fieldBytes:fields) size hasId opening
              _ | B.isPrefixOf "id:" clean -> next fields eventSize (not (B.null (B.dropWhile (==32) (B.drop 3 clean)))) opening
                | not (B.null clean) -> next fields eventSize hasId opening
                | null fields -> next [] 0 False opening
                | rev == November2025 && opening && hasId && eventSize == 0 -> reset
                | otherwise -> do
                    let payload = B.intercalate "\n" (reverse fields)
                    case decodeStrict' payload of
                      Just v | field "jsonrpc" v == Just (String "2.0") ->
                        case (field "method" v,field "id" v) of
                          (Just (String m),Nothing) | T.isPrefixOf "notifications/" m -> reset
                          (Just (String "ping"),Just i) | rev==November2025 && validPing v ->
                            respond (pong i) >> reset
                          (Nothing,Just _) | get "id" v == rid && rid /= Nothing -> pure payload
                          _ -> problem "SSE unrelated message"
                      _ -> problem "SSE malformed event"
