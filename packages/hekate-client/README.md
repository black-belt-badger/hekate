# hekate-client

Use `hekate-client == 0.1.0.0` with `hekate-shared == 0.1.0.0`. Import
`Hekate.Client` for connection, review, execution and cleanup,
`Hekate.Shared` for definitions and dates and `Hekate.Shape` for records.
[Buyer](examples/Buyer.hs) and [Checkout](examples/Checkout.hs) show a
reviewed purchase. The publisher dependency below belongs only to the
separate child. See the [license](LICENSE).

## Try a read-only tool

Use GHC 9.10.3, Cabal 3.16.1.0, Python 3.11+, Bash and GNU timeout on
Linux. Prepare two independent directories, one per role. Set
`HEKATE_CLIENT` and `HEKATE_SERVER` to their absolute paths. In each,
unpack `hekate-shared-0.1.0.0` and the matching role archive, renaming
the directories to the package names without version suffixes. A copy of
the corresponding package directories from a checkout works too.

In each directory create `cabal.project` with
`packages: hekate-shared hekate-client` for the caller or
`packages: hekate-shared hekate-server` for the publisher. Add
`index-state: 2026-12-08T00:00:00Z` and `optimization: False` on separate
lines. Use one Cabal store. Run `cabal update` and then
`cabal build --only-dependencies all` in each project before going offline.
Keep the publisher's Red.hs and red.py in its examples directory.

In a third, empty directory save the following as `Call.hs`.

```haskell
{-# LANGUAGE OverloadedStrings #-}
module Main where

import Hekate.Client
import Hekate.Shared
import Hekate.Shape (noArguments)
import System.IO (hClose)
import System.Process

main :: IO ()
main = mapM_ run [("2025-11-25", November2025), ("2026-07-28", July2026)]
  where
    run (date, rev) = do
      let child = (proc "./red" [date]) {std_in = CreatePipe, std_out = CreatePipe}
      withCreateProcess child $ \inPipe outPipe _ pid -> do
        input <- maybe (fail "missing stdin") pure inPipe
        output <- maybe (fail "missing stdout") pure outPipe
        link <- stdio rev output input
        Right query <- pure (readText "red" noArguments ())
        (result, cleanup) <- withClient (standardSettings rev Stdio) link $ \client -> do
          end <- deadlineAfter 5000
          Right answer <- withInteraction client end query $ \owner -> do
            Snapshot _ (Offered choice) <- snapshot owner
            Just job <- authorize owner choice
            Updated <- execute job
            Snapshot _ (Ended (Accepted blocks _)) <- snapshot owner
            pure blocks
          pure answer
        Clean <- awaitCleanup cleanup
        hClose input
        status <- waitForProcess pid
        print (date, result, status)
```

From that third directory build the independent publisher and caller.
The caller starts the red child and the Python driver exercises the same binary.

```bash
set -euo pipefail
export GHC_ENVIRONMENT=-
unset GHC_PACKAGE_PATH
(cd "$HEKATE_SERVER" && cabal build --offline lib:hekate-server)
(cd "$HEKATE_CLIENT" && cabal build --offline lib:hekate-client)
store=$(cabal path --output-format=json | python3 -c 'import json,sys; print(json.load(sys.stdin)["compiler"]["store-path"]+"/package.db")')
opts=(-i -Wall -Werror -threaded -hide-all-packages -package-db "$store" -package base -package hekate-shared)
publisher="$HEKATE_SERVER/hekate-server/examples"
cp "$publisher/Red.hs" .
ghc "${opts[@]}" -package-db "$HEKATE_SERVER/dist-newstyle/packagedb/ghc-9.10.3" -package hekate-server Red.hs -o red
ghc "${opts[@]}" -package-db "$HEKATE_CLIENT/dist-newstyle/packagedb/ghc-9.10.3" -package hekate-client -package process Call.hs -o caller
timeout 20 ./caller
python3 "$publisher/red.py" ./red
```

Expect `("2025-11-25",["#ff0000"],ExitSuccess)` and the same result for
`2026-07-28`. The driver shows an extra field refused with `isError: true`,
a non-object rejected with protocol error −32602 and a successful next call.
It closes stdin and checks for a clean exit with no extra output.

The example trusts a local read. Supported shapes are the empty record and
named products of text and portable integers from −9007199254740991 through
9007199254740991. Use `pack` and `unpackAt Closed` for exact fields or
`Project` to accept extra fields. A monotonic deadline covers review and
execution. Callbacks and cleanup must cooperate. Keep the watch and completion
ticket for observations after interruption. A possible issue requires
reconciliation by stable identity before considering another action. Never
replay a write to find out what happened.
