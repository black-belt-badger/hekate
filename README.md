# Hekate

[Documentation](docs/README.md)

Use `hekate-0.1.0.0` to call or publish MCP tools over stdio or a bounded HTTP adapter.
The library exposes [Hekate](src/Hekate.hs), [Hekate.Host](src/Hekate/Host.hs)
and [Hekate.Shape](src/Hekate/Shape.hs). Hekate builds on Dr Shade’s original Haskell MCP library.
See the [acknowledgement and license](PROVENANCE.md). No release to Hackage is assumed.

## Try a read-only tool

From a clone, run `./scripts/hekate bootstrap` with the [Linux prerequisites](CONTRIBUTING.md).
For a Stack application add the absolute path to the Hekate package to
`packages` alongside your own package, use LTS 24.67 and depend on
`hekate == 0.1.0.0`. [Triage](https://github.com/black-belt-badger/hekate/blob/fd7efce79a3c3db0b29279ac88f238bd322808af/triage/package.yaml) does that in this project.

To try the same public boundary from an empty directory, export `HEKATE` as
the absolute path to the library checkout or unpacked library. Use GHC 9.10.3,
Cabal 3.16.1.0 and Python 3.11+. For a bootstrapped clone,
`source "$HEKATE/.hekate/env"` selects its tools and package caches.
Save this caller as `Call.hs` in the empty directory.

```haskell
{-# LANGUAGE OverloadedStrings #-}
module Main where

import Hekate
import Hekate.Host (stdio)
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

Install into an isolated build database, then compile and run from that same
consumer directory. The [publisher](examples/Red.hs) runs as a child. The
[Python driver](examples/red.py) sends additional requests on each connection.

```bash
set -euo pipefail
build="$PWD/build"
(cd "$HEKATE" && cabal build --builddir="$build" lib:hekate)
store=$(cabal path --output-format=json | python3 -c 'import json,sys; print(json.load(sys.stdin)["compiler"]["store-path"]+"/package.db")')
opts=(-i -Wall -Werror -threaded -hide-all-packages -package-db "$store" -package-db "$build/packagedb/ghc-9.10.3" -package base -package hekate)
cp "$HEKATE/examples/Red.hs" .
ghc "${opts[@]}" Red.hs -o red
ghc "${opts[@]}" -package process Call.hs -o caller
timeout 20 ./caller
python3 "$HEKATE/examples/red.py" ./red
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

## First call through Triage

1. Read the ticket. The local queue application explicitly trusts its read-only operations.
2. Resolve the proposed write through the current dated profile. Find one compatible entry across the entire bounded catalogue. Release the lane and present the declaration, title, version, assignee and operation ID to the application.
3. Check local policy and ask for approval. Approval permits an immediate effect. The shared supervisor serializes each attempt. Re-read the catalogue and compare the entire selected JSON value, the managed context and the session generation before invoking.
4. If July requests another round, ask again. Revalidate the original binding on every attempted continuation. A restored lookup also requires a fresh decision.
5. The SQLite service conditionally assigns one version. Retain the approved title and revision before issue. After loss, a fresh process can verify a receipt against that approval. A lookup by identity alone returns `assignment-found` and leaves settlement open. An unresolved query gives no permission to repeat a write.

The [independent Python peer](https://github.com/black-belt-badger/hekate/blob/fd7efce79a3c3db0b29279ac88f238bd322808af/triage/peer.py) and [Haskell caller](https://github.com/black-belt-badger/hekate/blob/fd7efce79a3c3db0b29279ac88f238bd322808af/triage/app/Main.hs) share no implementation modules. The queue is a second executable consumer alongside the purchase workflow.

## What happens during a purchase

A buyer reviews three items at 250 minor units in PLN. Approval permits one call that can complete immediately. The seller may instead ask for another review. The buyer checks the terms again on every round. A final total of 749 means reconcile even after the response correlated. Losing the response after issue means uncertainty. An interrupted release after a checked 750 preserves the confirmed amount and adds a separate cleanup problem.

```haskell
(action, view) <- preparePurchase client deadline (Basket "north" 3 250)
-- Give view to the supervisor before scheduling the worker.
workerResult <- runPurchase action reviewOrder
latest <- pollPurchase view
```

[Checkout](examples/Checkout.hs) provides that application policy. [Buyer](examples/Buyer.hs) and [Seller](examples/Seller.hs) compile separately against the installed package. The [relay](checks/conversations.py) inspects JSON lines, approval transcripts, identifiers, private declarations and seller effects. The [settlement test](checks/WorkRetention.hs) exercises the same buyer policy under controlled scheduling.

## Architecture

| Layer | Owns | Boundary |
| --- | --- | --- |
| Application | Order identity, reviewed values, decision and reconciliation | Keep PurchaseView before dispatch. A local identifier dies with the process. |
| [Public owner](src/Hekate.hs) | Current round and observer cursor | Compare the whole choice at claim. A worker cannot retrieve a successor or change the request. |
| [Client](src/Hekate/Client.hs) | Lookup, compatibility, interpretation and continuation delivery | Revalidate a fresh catalogue and the pinned context. Publish a checked answer independently of release. |
| [Operation](src/Hekate/Attempt.hs) | Phase, receipts, open and running flags, attempt and shared epoch | Reserve under context, endpoint and interaction gates. A reservation remains potentially effective after closure. |
| [Host](src/Hekate/Host.hs) | Publisher modes, connection adapters and cleanup | A synchronous handler can finish or refuse. Only July interactive publishers can ask again. |
| [Server](src/Hekate/Server.hs) and [stdio](src/Hekate/Stdio.hs) | Dated envelopes, pairing and framing | Validate requests before effects, preserve usable identifiers, bound concurrent work. |

The cursor serializes review and the initial claim. A separate bounded operation gate serializes sealing, claim release, reservation and promotion. Neither closure nor claim release waits for the cursor. The same grant can succeed only once, including when a worker finishes with a retryable lookup failure. Human decisions and notifications run outside the supervisor gate. During selection and execution the supervisor holds its own gate across transport I/O. The cursor and admission gates are released before I/O. A connection still has one outbound lane. A busy lane does not queue permission. A retry needs a fresh choice, even within the same numbered round. A watch remains attached to its original round while the shared journal can advance. Every later observation therefore identifies both the round and its disposition.

## When the owner leaves

The gate decides what may still happen. If closure wins, new business reservations and new follow-up handoffs are forbidden. An earlier business reservation remains potentially effective. A result already published survives release failure. If a handoff won first, the earlier watch keeps that handoff and the shared journal records any subsequent abandonment. The [original controls](checks/OwnerHandoff.hs) cover both orderings. [Handoff](checks/Handoff.hs) also checks competing failures, cancellation, clock exceptions and cleanup. [Reader contention tests](checks/Boundary.hs) hold the cursor while each finalizer completes.

## Protocol scope

Only the [2026-07-28 revision](https://modelcontextprotocol.io/specification/2026-07-28) and [2025-11-25 revision](https://modelcontextprotocol.io/specification/2025-11-25) are in scope. The [July changelog](https://modelcontextprotocol.io/specification/2026-07-28/changelog) records the transition. Both dates cover tools client and server, stdio and a limited HTTP adapter. November uses initialization and pairing. July uses discovery, per-request metadata and optional state-only follow-ups. The quote agreement is private July metadata. The opening-hours example works on both dates.

The suite uses child processes, controlled adapters, a loopback Warp server and an HTTP relay. The HTTP client corpus includes simulated framed exchanges. Hekate supports selected schema and text shapes, no general task engine, no full JSON Schema validator, no durable order store and no general remote deployment. See [policy and limits](RUNTIME.md).

Triage's [HTTP helper](https://github.com/black-belt-badger/hekate/blob/fd7efce79a3c3db0b29279ac88f238bd322808af/triage/post.py) accepts JSON only and reports SSE as a
media failure. The [July publisher](RUNTIME.md#july-interim-response-metadata)
omits optional server identity on interim state-only input requests.

## Further reading

- [Public API](API.md), [dated runtime policy](RUNTIME.md) and [Triage guide](https://github.com/black-belt-badger/hekate/blob/fd7efce79a3c3db0b29279ac88f238bd322808af/triage/README.md)
- [Formal models](FORMAL.md), [verification map](VERIFICATION.md) and [contributing](CONTRIBUTING.md)
- [Triage regression scenarios](https://github.com/black-belt-badger/hekate/blob/fd7efce79a3c3db0b29279ac88f238bd322808af/triage/TESTING.md)
