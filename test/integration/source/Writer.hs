{-# LANGUAGE OverloadedStrings #-}
-- A deterministic stdio adapter. The peer produces real response bytes.
-- The script orders local callbacks, including a delayed write acknowledgment.
module Writer (exercise) where

import Control.Monad (unless,when)
import Data.Aeson (Value(..),decodeStrict',object,(.=))
import Data.IORef
import Data.Text (Text)
import qualified Author
import Consumer
import Hekate.Client.Engine
import Scope (cleanScope)
import Hekate.Contract
import qualified Hekate.Client.Runtime as R
import qualified Hekate.Server.Engine as S
import Hekate.Wire (bytes,field,rpc)

exercise :: (Text -> Exchange -> Exchange) -> IO ()
exercise capture = mapM_ exerciseDate [November2025,July2026]
  where
    exerciseDate rev = do
      counters <- newIORef 0
      let one script expected = do
            svc <- Author.service rev Stdio 20 "Region" counters
            let exchange = capture "writer-barrier" (S.exchange svc)
            controls <- newIORef ([] :: [Value])
            let send frame@(Frame _ request) = do
                  reply@(Response _ _ body) <- exchange frame
                  case decodeStrict' request of
                    Just req | field "method" req == Just (String "tools/call"),
                              Just ident <- field "id" req -> do
                      let ordered state [] = pure state
                          ordered state (event:more) = do
                            when (event == R.Reply) $
                              unless ((decodeStrict' body >>= field "id") == Just ident)
                                (fail "uncorrelated reply in writer test")
                            let (next,effects) = R.step 0 100 state event
                            when (elem R.CancelIssued effects) $ do
                              let msg = rpc Nothing "notifications/cancelled"
                                    (object ["requestId" .= ident])
                              _ <- exchange (Frame [] (bytes msg))
                              modifyIORef' controls (msg:)
                            ordered next more
                      final <- ordered R.Writing script
                      unless (final == R.Stopped) (fail "writer not retired")
                      sent <- readIORef controls
                      unless (length sent == expected &&
                           all (\m -> (field "params" m >>= field "requestId") == Just ident) sent)
                        (fail "unexpected cancellation frame")
                      fail "scripted caller stop"
                    _ -> pure reply
            link <- fixture send
            answer <- cleanScope (defaults rev Stdio (pure 0)) link $ \c -> finish <$> start c 100 "north"
            case answer of
              Finished ledger (Failed _ _) | effectEvidence ledger == PossiblyIssued -> pure ()
              _ -> fail "cancellation lost its receipt"
      one [R.Cancel,R.Reply,R.Written] 0
      one [R.Expire,R.Reply,R.Written] 0
      one [R.Cancel,R.Written] 1
      one [R.Cancel,R.Close,R.Written] 0
      putStrLn ("PASS controlled stdio cancellation bytes and IDs " ++ show rev)
