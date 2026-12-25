# Haskell MCP v14.14

Triage returns tool execution errors for invalid inputs to known tools. The model checks dated import through the composed transition relation and verifies overlapping shutdown against previously observed callback results.

[BBB #1](https://github.com/black-belt-badger/haskell-mcp/issues/1) · Private experiment on `issue-1-library-review` based on [0801b15](https://github.com/black-belt-badger/haskell-mcp/tree/0801b1505c9ba459006b7b0f4d8a74a47b9889ba)

[Public API](API.md) · [Runtime](RUNTIME.md) · [Model](FORMAL.md) · [Patch history](REVIEW.md) · [Acceptance](ACCEPTANCE.md) · [Runnable Triage](triage/README.md)

The runtime checks each adapter's returned unit while it can still classify an error. A failed release prevents reuse, and a cooperative shutdown completes its ticket even when both callbacks fail. Triage keeps successful rows in a partially failed pair and distinguishes known reasons for refusal. [Ten bounded models](FORMAL.md) run before the [executable checks](ACCEPTANCE.md).

A reviewer can see a tool's declaration before approving its first invocation. A shared supervisor can serialize operations while leaving the connection free during human review. Domain reconciliation stays in the application. Exact typed compatibility retains its previous acceptance boundary and gains a path-specific diagnostic during review.

The two target dates are [2026-07-28](https://modelcontextprotocol.io/specification/2026-07-28) and [2025-11-25](https://modelcontextprotocol.io/specification/2025-11-25), as identified by the [July changelog](https://modelcontextprotocol.io/specification/2026-07-28/changelog). The private package is `mcp-fourteen-0.0.14.14`. Its three exposed modules, signatures and constructors are unchanged from v14.

## First call through Triage

1. Read the ticket. The local queue application explicitly trusts its read-only operations.
2. Resolve the proposed write through the current dated profile. Find one compatible entry across the entire bounded catalogue. Release the lane and present the declaration, title, version, assignee and operation ID to the application.
3. Check local policy and ask for approval. Approval permits an immediate effect. The shared supervisor serializes each attempt. Re-read the catalogue and compare the entire selected JSON value, the managed context and the session generation before invoking.
4. If July requests another round, ask again. Revalidate the original binding on every attempted continuation. A restored lookup also requires a fresh decision.
5. The SQLite service conditionally assigns one version. Retain the approved title and revision before issue. After loss, a fresh process can verify a receipt against that approval. A lookup by identity alone returns `assignment-found` and leaves settlement open. An unresolved query gives no permission to repeat a write.

The [independent Python peer](triage/peer.py) and [Haskell caller](triage/app/Main.hs) share no implementation modules. The queue is a second executable consumer alongside the purchase workflow. The original Triage experiment, v14, demo and v13.2 stay separate. No migration or release is implied.

## What happens during a purchase

A buyer reviews three items at 250 minor units in PLN. Approval permits one call that can complete immediately. The seller may instead ask for another review. The buyer checks the terms again on every round. A final total of 749 means reconcile even after the response correlated. Losing the response after issue means uncertainty. An interrupted release after a checked 750 preserves the confirmed amount and adds a separate cleanup problem.

```haskell
(action, view) <- preparePurchase client deadline (Basket "north" 3 250)
-- Give view to the supervisor before scheduling the worker.
workerResult <- runPurchase action reviewOrder
latest <- pollPurchase view
```

[Checkout](examples/Checkout.hs) provides that application policy. [Buyer](examples/Buyer.hs) and [Seller](examples/Seller.hs) compile separately against the installed package. The [relay](checks/conversations.py) inspects JSON lines, approval transcripts, identifiers, private declarations and seller effects. The [settlement test](checks/Twelve.hs) exercises the same buyer policy under controlled scheduling.

## Architecture

| Layer | Owns | Boundary |
| --- | --- | --- |
| Application | Order identity, reviewed values, decision and reconciliation | Keep PurchaseView before dispatch. A local identifier dies with the process. |
| [Public owner](src/MCP.hs) | Current round and observer cursor | Compare the whole choice at claim. A worker cannot retrieve a successor or change the request. |
| [Client](src/MCP/Client.hs) | Lookup, compatibility, interpretation and continuation delivery | Revalidate a fresh catalogue and the pinned context. Publish a checked answer independently of release. |
| [Operation](src/MCP/Attempt.hs) | Phase, receipts, open and running flags, attempt and shared epoch | Reserve under context, endpoint and interaction gates. A reservation remains potentially effective after closure. |
| [Host](src/MCP/Host.hs) | Publisher modes, connection adapters and cleanup | A synchronous handler can finish or refuse. Only July interactive publishers can ask again. |
| [Server](src/MCP/Server.hs) and [stdio](src/MCP/Stdio.hs) | Dated envelopes, pairing and framing | Validate requests before effects, preserve usable identifiers, bound concurrent work. |

The cursor serializes review and the initial claim. A separate bounded operation gate serializes sealing, claim release, reservation and promotion. Neither closure nor claim release waits for the cursor. The same grant can succeed only once, including when a worker finishes with a retryable lookup failure. Human decisions and notifications run outside the supervisor gate. During selection and execution the supervisor holds its own gate across transport I/O. The cursor and admission gates are released before I/O. A connection still has one outbound lane. A busy lane does not queue permission. A retry needs a fresh choice, even within the same numbered round. A watch remains attached to its original round while the shared journal can advance. Every later observation therefore identifies both the round and its disposition.

## When the owner leaves

The gate decides what may still happen. If closure wins, new business reservations and new follow-up handoffs are forbidden. An earlier business reservation remains potentially effective. A result already published survives release failure. If a handoff won first, the earlier watch keeps that handoff and the shared journal records any subsequent abandonment. The [original controls](checks/Thirteen.hs) cover both orderings. [Handoff](checks/Handoff.hs) also checks competing failures, cancellation, clock exceptions and cleanup. [Reader contention tests](checks/Boundary.hs) hold the cursor while each finalizer completes.

## Protocol scope

Only the [2026-07-28 revision](https://modelcontextprotocol.io/specification/2026-07-28) and [2025-11-25 revision](https://modelcontextprotocol.io/specification/2025-11-25) are in scope. The [July changelog](https://modelcontextprotocol.io/specification/2026-07-28/changelog) records the transition. Both dates cover tools client and server, stdio and a limited HTTP adapter. November uses initialization and pairing. July uses discovery, per-request metadata and optional state-only follow-ups. The quote agreement is private July metadata. The opening-hours example works on both dates.

The suite uses child processes, controlled adapters, a loopback Warp server and an HTTP relay. The HTTP client corpus includes simulated framed exchanges. The prototype supports selected schema and text shapes, no general task engine, no full JSON Schema validator, no durable order store and no general remote deployment. See [policy and limits](RUNTIME.md).

## Run locally

Use Linux, GHC 9.10.3, a populated offline Cabal store, Bash, GNU timeout, Java 21 and Python 3.11 or newer. [Library dependencies](mcp-fourteen.cabal) include aeson, scientific, text, bytestring, deepseq and base64-bytestring. Test hosts also use containers, unix, wai, warp, http-types and case-insensitive. Set CABAL_DIR and MCP_DEMO_STORE for a custom store. Allow loopback for the full suite. Set TLA2TOOLS to the [pinned verifier](FORMAL.md#reproduce).

```bash
out=$(mktemp -d)
bash formal/check.sh "$out/first"
bash formal/reviewed.sh "$out/extended"
bash formal/admission.sh "$out/admission"
bash formal/intake.sh "$out/intake"
bash formal/delivery.sh "$out/delivery"
bash formal/owner.sh "$out/owner"
bash formal/receipt.sh "$out/receipt"
bash formal/response.sh "$out/response"
bash formal/cleanup.sh "$out/cleanup"
bash formal/history.sh "$out/history"
bash check.sh --intake-only
bash check.sh --fourteen-only
bash triage/verify.sh "$out/queue"
bash check.sh --handoff-only
bash check.sh --patch-only "$out/patch"
bash check.sh --thirteen-only
bash checks/installed.sh
bash verify.sh "$out/full"
cat "$out/full/results.json"
sha256sum -c "$out/full/source.sha256"
```

`checks/installed.sh` builds the source archive, registers the library in an isolated build database, runs the two consumer programs, probes the public boundary and checks heap residency. `verify.sh` starts from a new external directory, checks all ten models first, then runs the full suite, installed consumers and deliberate faults in separate copies. No demo path is required.
