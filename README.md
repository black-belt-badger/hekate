# Hekate

Call and publish MCP tools over stdio or a bounded HTTP adapter.
The host application chooses the process, permissions and recovery policy.

| What you build | Local dependencies at 0.1.0.0 | Start here |
| --- | --- | --- |
| Caller | hekate-client and hekate-shared | [Caller guide](packages/hekate-client/README.md) |
| Publisher | hekate-server and hekate-shared | [Publisher guide](packages/hekate-server/README.md) |
| Both in one host | Both roles with a single hekate-shared | [Typed exchange](packaging/joint.hs) and [contracts](packages/hekate-shared/README.md) |

Use the [migration table](docs/user/api.md#migrating-imports) for the
breaking import change. For Stack add the corresponding package directories
to `packages` and use LTS 24.67. For Cabal list the same local paths in
`cabal.project`. No Hackage release is assumed.

[User guide](docs/user/README.md) · [Examples](examples/README.md) · [Development](CONTRIBUTING.md) · [Documentation](docs/README.md)

From a clone, follow [Linux setup](CONTRIBUTING.md) and run
`./tools/verify-release package` for an automated run of the examples
below and the [Triage walkthrough](examples/triage/README.md#try-it).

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

## First call through Triage

1. Read the ticket. The local queue application explicitly trusts its read-only operations.
2. Resolve the proposed write through the current dated profile. Find one compatible entry across the entire bounded catalogue. Release the lane and present the declaration, title, version, assignee and operation ID to the application.
3. Check local policy and ask for approval. Approval permits an immediate effect. The shared supervisor serializes each attempt. Re-read the catalogue and compare the entire selected JSON value, the managed context and the session generation before invoking.
4. If July requests another round, ask again. Revalidate the original binding on every attempted continuation. A restored lookup also requires a fresh decision.
5. The SQLite service conditionally assigns one version. Retain the approved title and revision before issue. After loss, a fresh process can verify a receipt against that approval. A lookup by identity alone returns `assignment-found` and leaves settlement open. An unresolved query gives no permission to repeat a write.

The [independent Python peer](examples/triage/peer.py) and [Haskell caller](examples/triage/app/Main.hs) share no implementation modules. The queue is a second executable consumer alongside the purchase workflow.

## What happens during a purchase

A buyer reviews three items at 250 minor units in PLN. Approval permits one call that can complete immediately. The seller may instead ask for another review. The buyer checks the terms again on every round. A final total of 749 means reconcile even after the response correlated. Losing the response after issue means uncertainty. An interrupted release after a checked 750 preserves the confirmed amount and adds a separate cleanup problem.

```haskell
(action, view) <- preparePurchase client deadline (Basket "north" 3 250)
-- Give view to the supervisor before scheduling the worker.
workerResult <- runPurchase action reviewOrder
latest <- pollPurchase view
```

[Checkout](packages/hekate-client/examples/Checkout.hs) provides that application policy. [Buyer](packages/hekate-client/examples/Buyer.hs) and [Seller](packages/hekate-server/examples/Seller.hs) compile separately against their installed role packages. The [relay](packaging/haskell/conversations/Conversations.hs) inspects JSON lines, approval transcripts, identifiers, private declarations and seller effects. The [settlement test](test/integration/public/WorkRetention.hs) exercises the same buyer policy under controlled scheduling.

## Architecture

See the [generated project dependency overview](https://black-belt-badger.github.io/hekate/), the [observed C4 scenarios](https://black-belt-badger.github.io/hekate/c4/),
or the [repository build views](derived/repo/diagrams/README.md).
The [diagram commands](tools/diagrams/README.md) regenerate and verify these files.

| Layer | Owns | Boundary |
| --- | --- | --- |
| Application | Order identity, reviewed values, decision and reconciliation | Keep PurchaseView before dispatch. A local identifier dies with the process. |
| [Public owner](packages/hekate-client/src/Hekate/Client.hs) | Current round and observer cursor | Compare the whole choice at claim. A worker cannot retrieve a successor or change the request. |
| [Client](packages/hekate-client/src/Hekate/Client/Engine.hs) | Lookup, compatibility, interpretation and continuation delivery | Revalidate a fresh catalogue and the pinned context. Publish a checked answer independently of release. |
| [Operation](packages/hekate-client/src/Hekate/Client/Attempt.hs) | Phase, receipts, open and running flags, attempt and shared epoch | Reserve under context, endpoint and interaction gates. A reservation remains potentially effective after closure. |
| [Publisher](packages/hekate-server/src/Hekate/Server.hs) | Publisher modes and handler construction | A synchronous handler can finish or refuse. Only July interactive publishers can ask again. |
| [Server](packages/hekate-server/src/Hekate/Server/Engine.hs) and [stdio](packages/hekate-server/src/Hekate/Server/Stdio.hs) | Dated envelopes, pairing and framing | Validate requests before effects, preserve usable identifiers, bound concurrent work. |

The cursor serializes review and the initial claim. A separate bounded operation gate serializes sealing, claim release, reservation and promotion. Neither closure nor claim release waits for the cursor. The same grant can succeed only once, including when a worker finishes with a retryable lookup failure. Human decisions and notifications run outside the supervisor gate. During selection and execution the supervisor holds its own gate across transport I/O. The cursor and admission gates are released before I/O. A connection still has one outbound lane. A busy lane does not queue permission. A retry needs a fresh choice, even within the same numbered round. A watch remains attached to its original round while the shared journal can advance. Every later observation therefore identifies both the round and its disposition.

## When the owner leaves

The gate decides what may still happen. If closure wins, new business reservations and new follow-up handoffs are forbidden. An earlier business reservation remains potentially effective. A result already published survives release failure. If a handoff won first, the earlier watch keeps that handoff and the shared journal records any subsequent abandonment. The [original controls](test/integration/public/OwnerHandoff.hs) cover both orderings. [Handoff](test/integration/public/Handoff.hs) also checks competing failures, cancellation, clock exceptions and cleanup. [Reader contention tests](test/mutations/Boundary.hs) hold the cursor while each finalizer completes.

## Protocol scope

Only the [2026-07-28 revision](https://modelcontextprotocol.io/specification/2026-07-28) and [2025-11-25 revision](https://modelcontextprotocol.io/specification/2025-11-25) are in scope. The [July changelog](https://modelcontextprotocol.io/specification/2026-07-28/changelog) records the transition. Both dates cover tools client and server, stdio and a limited HTTP adapter. November uses initialization and pairing. July uses discovery, per-request metadata and optional state-only follow-ups. The quote agreement is private July metadata. The opening-hours example works on both dates.

The suite uses child processes, controlled adapters, a loopback Warp server and an HTTP relay. The HTTP client corpus includes simulated framed exchanges. Hekate supports selected schema and text shapes, no general task engine, no full JSON Schema validator, no durable order store and no general remote deployment. See [policy and limits](docs/developer/runtime.md).

Triage's [HTTP helper](examples/triage/post.py) accepts JSON only and reports SSE as a
media failure. The [July publisher](docs/developer/runtime.md#july-interim-response-metadata)
omits optional server identity on interim state-only input requests.

## Further reading

- [Public API](docs/user/api.md), [dated runtime policy](docs/developer/runtime.md) and [Triage guide](examples/triage/README.md)
- [Formal models](docs/developer/formal/README.md), [verification map](docs/developer/verification.md) and [contributing](CONTRIBUTING.md)
- [Triage regression scenarios](docs/developer/verification.md#triage-regression-scenarios)

## Acknowledgement

Dr Shade is the original author of the Haskell MCP library. The
[import-v14.14 tag](https://github.com/black-belt-badger/hekate/tree/import-v14.14)
preserves the [original source and records at c210d1e](https://github.com/black-belt-badger/hekate/tree/c210d1ec27f8c7d9693b2c8e888c10cb88581e69).
See the [BSD-3-Clause license](LICENSE) for Tom Wells’s copyright and distribution terms.
