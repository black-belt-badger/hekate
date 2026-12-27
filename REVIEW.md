# v14.14 corrective patch

The [shutdown regression](FORMAL.md#shutdown-schedule-coverage-in-v1414) checks both completion orders for all eight callback result triples. The overview links here under “Patch history”.

# v14.13 corrective patch

The two formal corrections are recorded in [FORMAL.md](FORMAL.md). The installed overlap consumer distinguishes every combination of callback outcomes. The [Triage contract](triage/FINDINGS.md) covers protocol errors and tool execution errors for November and July.

## v14.12 corrective patch

The six functional corrections have regression coverage in checks/Decisions.hs, checks/versions.py, triage/arguments.py and triage/offer_clock.py. The model additions and acceptance requirements are described in FORMAL.md and ACCEPTANCE.md.

## V14.11 response to the v14.10 acceptance review

The application architecture and [three public modules](API.md) remain unchanged. The only library implementation changes are in [Attempt](src/Hekate/Attempt.hs). The two dated tools profiles remain 2026-07-28 and 2025-11-25. The demo remains frozen.

| Finding | Correction and regression |
| --- | --- |
| 1. Release uncertainty lost | Demand the finalizer's unit inside the release timer and exception handler. Record failure and quarantine before another request. A reverse 404 with uncertain release cannot start a repair. [CleanupBoundary](checks/CleanupBoundary.hs) pairs eager and deferred drivers. |
| 2. Completion ticket lost | Check stop and disposal independently inside their handlers. Preserve both failures and prior quarantine. The same consumer reads the ticket twice, including after an exceptional callback exit. [Cleanup](formal/Cleanup.tla) checks the finite publication rule. |
| 3. Parent released too early | [BeforeSettlement](formal/Response.tla) requires zero parent releases before settlement. The single active child control fails at close. |
| 4. Late callback changes the pending verdict | [JoinFrozen](formal/Response.tla) protects both admission and overlap evidence through the join. [ReplyScope](checks/ReplyScope.hs) rejects saved ID 77 while child 1 is active and checks child-first release. |
| 5. Second read rewritten | [KeepRead](formal/Receipt.tla) protects delivery and issue outside a read, even when a rewrite would leave them mutually consistent. |
| 6. Partial reads hide the successful sibling | [Triage](triage/app/Main.hs) keeps per-key results in input order and a failing exit status. [Expiry](triage/expiry.py) and [retirement](triage/retirement.py) cover repair. |
| 7. Refusals look identical | The CLI shows bounded reasons for recognized queue refusals and a fixed fallback for unknown content. [Diagnostics](triage/diagnostics.py) checks JSON and terminal output across both dates and bindings. |

The [model checks](FORMAL.md) ran before the prototype changes. [Four deliberate regressions](checks/mutate-cleanup.py) must fail for their assigned reasons. The [acceptance matrix](ACCEPTANCE.md) retains the previous checks. Independent acceptance and adoption remain open.

# V14.10 response to the v14.9 acceptance review

The three exposed modules and the application architecture are unchanged. [Acceptance](ACCEPTANCE.md) defines the required outcomes. Only November 2025 and July 2026 tools profiles are in scope.

| Finding | Correction and regression |
| --- | --- |
| 1. Deferred head | [Attempt](src/Hekate/Attempt.hs) evaluates each head under its acquisition guard. [Head](checks/Head.hs) pairs eager and deferred failure after one effect. |
| 2. Lost retirement status | [Triage](triage/peer.py) keeps HTTP 404 on stale readiness without a JSON-RPC reply. [Retirement](triage/retirement.py) compares both sides of capacity, DELETE and the old status. |
| 3. Overlapping replies | [ReplyScope](checks/ReplyScope.hs) checks both ID orders. One active callback owns the control. A concurrent entrant fails before issue. |
| 4. Earlier fault masked | A rejected callback closes admission. The admitted child's diagnosis survives a catching reader and outranks a concurrent rejection. A 404 triggers at most one repair. |
| 5. Saved responder | The [response gate](src/Hekate/Attempt.hs) closes when the read ends. Join admitted work before settlement. Late callers cannot modify the journal, including after client disposal. |
| 6. Streaming cleanup | [Warp](examples/Peer.hs) separates routing from completion. [StreamScope](checks/StreamScope.hs) checks the first caller or writer failure through further interruptions. |
| 7. DELETE padding | [Retirement](triage/retirement.py) checks transport padding and duplicates on session and version fields. POST and DELETE share parsing under [RFC 9112](https://www.rfc-editor.org/rfc/rfc9112.html#section-5.1). |
| 8. Empty 204 | The queue omits Content-Length as required by [RFC 9110 section 8.6](https://www.rfc-editor.org/rfc/rfc9110.html#section-8.6). |
| 9. Missing Allow | The [method checks](checks/methods.py) require POST on [405 responses](https://www.rfc-editor.org/rfc/rfc9110.html#section-15.5.6) in both Warp modes and dates. |
| Owner entry gap | [Owner](formal/Owner.tla) checks caller and reader entry through the composed relation. |
| Receipt history gap | [Receipt](formal/Receipt.tla) constrains the actual first delivery, its stability and the full set of modes. |

[The new Response projection](FORMAL.md#response-admission-and-settlement) covers the host boundary. The model-to-program mapping remains manual. This private experiment awaits independent acceptance.

# V14.9 response to the eight acceptance findings

The three public modules, supervisor, review and grant API, single lane and retained watch are unchanged. Only the November 2025 and July 2026 tools profiles are in scope. The demo remains separate.

| Finding | Correction | Evidence required |
| --- | --- | --- |
| 1. Unreadable watch | [Attempt](src/Hekate/Attempt.hs) forces response fields under the entity guard and finishes the reverse diagnosis before modifying the journal. | [ResponseBoundary](checks/ResponseBoundary.hs) reads the same watch before and after the next review, including a deferred field on a known 404. |
| 2. Lost 404 | [Transport](triage/app/Transport.hs) receives the head from [the helper](triage/post.py) before requesting the entity. | [Paired reads](triage/expiry.py) count calls, repairs and later success under six delivery conditions and a November JSON-RPC error. |
| 3. Interrupted join | [Supervisor](triage/app/Supervisor.hs) assigns one stop to one helper. The caller waits for completion through additional interruptions, preserving the initial exception. | [PairScope](triage/PairScope.hs) checks the exact release and exit order for both dates and bindings. |
| 4. Lost clock exception | The reverse callback records failed admission and preserves the original exception across the enclosing adapter guard. | [ResponseBoundary](checks/ResponseBoundary.hs) covers normal, failed, cancelled and caught callback paths and checks zero unstarted child releases. |
| 5. Unsupported methods | The [queue](triage/peer.py) explicitly declines streaming GET and July DELETE. November DELETE retires the pairing. | [HTTP methods](triage/lifetime.py) checks status, allowed methods and the next list. |
| 6. Retained pairings | The client attempts disposal. The queue caps active and pending entries together at 16, retiring the least recently used. | [Census](triage/lifetime.py) measures the server after 24 client exits and exercises eviction independently. |
| 7. Stranded worker | [Owner](formal/Owner.tla) requires the worker actions through the composed relation, including each release outcome. | [Owner trials](formal/owner.sh) remove release after repeated interruptions, one outcome, delivery and join separately. |
| 8. Receipt precision | [Receipt](formal/Receipt.tla) independently constrains each delivery mode and release count at each stage. | [Receipt trials](formal/receipt.sh) reject batched releases and short-as-success. [Repair](checks/Repair.hs) checks acquisition and release identity including the handshake. |

See the [acceptance criteria](ACCEPTANCE.md) and [model limits](FORMAL.md). These changes remain a private experiment pending independent review.

# V14.8 response to the seven acceptance findings

The three public modules, architecture, approved bindings and two profiles are unchanged. [Acceptance](ACCEPTANCE.md) covers the original regressions and the new counterexamples.

| Finding | Change and regression |
| --- | --- |
| Caller escapes the shutdown barrier | [Stdio](src/Hekate/Stdio.hs) joins the same helper through further interruptions, preserving the first caller exception. [OwnerScope](checks/OwnerScope.hs) brackets the server inside a borrowed pool. |
| Receipt lookup charges padding | [Triage](triage/post.py) and the [relay](examples/relay.py) parse response fields individually. [Padding](triage/padding.py) compares the actual request charges. |
| Invalid July fields reach routing | [Warp](examples/Peer.hs) preserves raw octets. [Server](src/Hekate/Server.hs) and [Triage](triage/peer.py) validate recognized fields. [The HTTP matrix](checks/http_fields.py) includes valid encoded Unicode and invalid literal bytes. |
| Deferred entity failure blames the clock | [Attempt](src/Hekate/Attempt.hs) evaluates the entity under the adapter guard. [Entity](checks/Entity.hs) tests both evaluation orders and genuine November expiry. |
| Two recovery owners | [Repair](checks/Repair.hs) compares explicit and externally delivered interruption with clock, normal and short controls. Both settlement paths use one ownership rule. |
| Readiness checked only in isolation | [Admission](formal/Admission.tla) checks the real successor. The runner must detect loss of the dispatch edge. |
| Late change witness allows early drift | [Reviewed](formal/Reviewed.tla) checks availability while issued and witnesses the actual change edge. |

# V14.7 response to the four acceptance findings

The architecture, three public modules, approval rules and two dated profiles stay fixed. [Acceptance criteria](ACCEPTANCE.md) distinguish the experiment from the replay package.

| V14.6 finding | Correction and regression |
| --- | --- |
| Repeated cancellation or teardown interrupted release | [One sender per job](src/Hekate/Stdio.hs) owns interrupt delivery. [Booking](checks/booking.py) checks resource lifetime on both dates, including reader death before delivery and an explicit cleanup failure. |
| Legal HTTP padding rejected work | Both adapters strip outer SP and HTAB once per line. [Field probes](checks/fields.py) preserve decoded whitespace. The [CLI relay](triage/relay.py) verifies every approved assignment across dates. |
| A witness allowed commitment before a wrong-ID notice | [Intake](formal/Intake.tla) records event order and checks both worker steps. [Admission](formal/Admission.tla) checks both returns. [Delivery](formal/Delivery.tla) separates stop ownership from cleanup. |
| Full replay relied on a missing file | The distribution wrapper passes the newly generated `reverse.jsonl` by explicit path. A clean extraction must run through installed checks. |

## V14.6 response to the five acceptance findings

The architecture and public Haskell signatures stay unchanged. These are private changes on [BBB #1](https://github.com/black-belt-badger/haskell-mcp/issues/1). The demo remains frozen.

| V14.5 counterexample | V14.6 decision and regression |
| --- | --- |
| Valid readiness overtook a previously received call. | The [reader](src/Hekate/Stdio.hs) obtains a denial or a pending action from the [service](src/Hekate/Server.hs). Only active November calls enter the worker pool. Check the same pairing before running. [Drive delayed actions](checks/Intake.hs) and [pipeline actual messages](checks/readiness.py). |
| Cancellation interpreted a request-only token and missed July subscription IDs. | [Decode the dated notification](src/Hekate/Wire.hs). [Wait for a live handler](checks/CancelHost.hs), send the notification, then require a listing barrier before releasing the handler. [Check both effects and replies](checks/cancel_metadata.py). |
| Triage routed on the first repeated field. | [Require one occurrence](triage/peer.py) of each applicable July header. [Exercise both orders and identical repeats](triage/repeated.py) before creating and spending an offer. |
| A correct classifier hid rejection of a valid request. | [Check the actual successor relation](formal/Admission.tla) against independently allowed transitions. A separate [intake model](formal/Intake.tla) covers the worker race. |
| A terminal refusal omitted the inspected title. | [Print the quoted subject](triage/app/Main.hs) with the other four fields and differing pointer. [Compare paired terminals](triage/refusals.py) and preserve the JSON output. |

[Acceptance criteria](ACCEPTANCE.md) · [Model boundaries](FORMAL.md) · [Runtime rules](RUNTIME.md)

## V14.5 response to the six acceptance findings

The library architecture, exposed modules and public signatures stay unchanged. These changes apply to the private prototype and Triage. The original demo stays frozen.

| V14.4 observation | V14.5 correction and closure test |
| --- | --- |
| A second ticket named `+RTS` vanished from a successful read. Titles and operation IDs could also be consumed by GHC. | The [executable](triage/triage.cabal) passes arguments literally. [Test](triage/limits.py) both entry points, the three delimiters, a lookalike, approval fields, ordered rows, identity and changed-title controls. |
| A newly imported row could exceed the response frame. | [Budget](triage/peer.py) the compact revision-1 response row before opening SQLite. [Check](triage/limits.py) the exact edge, one byte over and the four original title sizes. Oversized imports leave the store untouched. |
| Invalid metadata could advance November readiness. | In [Haskell](src/Hekate/Server.hs) and [Triage](triage/peer.py), require an object only when metadata is present. [Exercise](checks/edges.py) silence, blocked calls, unchanged state and subsequent valid readiness over both bindings. |
| Reverse ping accepted malformed progress tokens. | [Share the request check](src/Hekate/Wire.hs). [Drive](checks/reverse.py) both clients between call and reply, including all July negative controls. |
| The July queue could route before validating a required mirrored name. | [Check](triage/peer.py) both the decoded name and the textual body source before routing. [Compare](checks/edges.py) tools, resources and prompts on both services. |
| Removing the aggregate limit or widening July logging policy escaped the formal checks. | [Separate oracles](formal/Admission.tla) catch both. Retain the joint-boundary witness and [exercise](triage/lookup.py) exact fits and adjacent refusals through real transports. |

[Acceptance criteria](ACCEPTANCE.md) · [Model boundaries](FORMAL.md) · [Operator guidance](triage/README.md)

## V14.4 response to the two acceptance findings

| Reproduction | Decision and regression |
| --- | --- |
| A compact writer could persist a valid row but the Haskell reader needed 72,003 bytes for a single quoted key. | [Triage](triage/peer.py) charges the reader’s encoding on import and before opening or consuming an offer. The Haskell CLI already measures its complete proposed successor. [Separate writer and reader](triage/lookup.py) cover exact limits, existing tickets, unexpired offers, large and small escapes and equal-sized tabs. |
| A malformed progress token, null metadata or unknown July logging level could accompany an assignment. | Validate supplied request metadata in [both services](src/Hekate/Server.hs) before effects. The [stdio reader](src/Hekate/Stdio.hs) performs the same admission check. [Run both peers](checks/metadata.py) through failed initial and final calls, then commit with the same valid offer. Preserve unrelated extension fields and November’s treatment of the July level. |

The [admission model](FORMAL.md#admission-and-recovery-across-writers) was checked first. These are local admission rules for the two dated tools profiles. No public Haskell type, export, caller-owned policy or schema changed. See [legacy recovery](triage/README.md#existing-stores) and the [acceptance criteria](ACCEPTANCE.md).

## V14.3 response to the six acceptance findings

The architecture and public library surface remain those of v14. Only offer construction changed inside the library. Triage remains a separate application and service.

| Finding | Required outcome |
| --- | --- |
| A readable ticket could become an unreadable receipt. | [Budget the successor](triage/app/Queue.hs) and enforce it again at the [service](triage/peer.py). [Read it back](triage/roundtrip.py) across dates and bindings, including after loss. |
| An invalid ID or a mixed envelope could reach a write. | [Reject before dispatch](triage/peer.py). [Check pairing, offers and durable state](triage/admission.py), then use the valid offer once. |
| A successful summary could retain caller buffers. | [Detach both names](src/Hekate/Client.hs) and test [initial](checks/ReviewHeap.hs) and [child](checks/ChildHeap.hs) choices against the installed package. |
| A missing first receipt could be classified as stopped without detection. | [Check initial absence](FORMAL.md#missing-receipts) independently of a later handoff, including a named negative control. |
| The peer ignored unsupported modes and rejected integral JSON decimals. | Exercise November task rejection, July capability objects and state-only retries. Normalize exact integral values before comparing offers. Keep fractional and Boolean inputs invalid. |
| A saved title could be impossible to pass back as an argument. | Reject imported U+0000 before prompting and before offering or committing. Keep literal backslashes and other representable titles usable. |

[Acceptance criteria](ACCEPTANCE.md) · [Queue limits](triage/README.md#receipt-limits)

## V14.2 response to the six acceptance findings

The public library exports, constructors and signatures remain unchanged. The Triage command contract changes to distinguish discovery from verification.

| Finding | Correction and required evidence |
| --- | --- |
| A rejected receipt could later verify by identity alone. | [Queue](triage/app/Queue.hs) shares one approval predicate between write and full read. [Recovery](triage/receipt.py) checks matching, conflicting and identity-only observations. Pinning applies to new writes. |
| Small histories retained large backing buffers. | [Client](src/Hekate/Client.hs) detaches diagnostic paths and nested keys and values. [Heap tests](checks/HistoryHeap.hs) compare slices with copies. Exact local values have a caller-controlled size. |
| Three altered models passed. | [Formal checks](FORMAL.md) distinguish sampling from clearing and observed evidence from business truth. All three mutants and a weaker identity predicate must fail. |
| Peer interoperability differed. | [Wire controls](triage/wire.py) check notification silence, decoded names, stale cursor recovery, extension objects and dated ping handling. |
| Clean preceded the child join. | [Transport](triage/app/Transport.hs) returns the child status. [Main](triage/app/Main.hs) publishes final cleanup after the join. [Process controls](triage/probe.py) keep the earlier claimed or verified outcome when the child exits 7. |
| Equivalent stopped watches used two constructors. | Preserve both routes and [document the match](API.md#diagnostics-and-settlement). [Callback pairs](checks/Callbacks.hs) require the same cause, journal evidence and terminal watch in both cases. |

## V14.1 response to the five acceptance findings

The v14.1 library change was in [supervise](src/Hekate.hs). The other corrections belong to the consumer, its peer and the formal checks. V14 public types, exports, client transport and grant state machine are unchanged.

| Finding | Correction and regression |
| --- | --- |
| 1. Stable field terms allowed an extra summary entry. | [Queue](triage/app/Queue.hs) checks the entire declaration against its own approved values before prompting. [Five variants](triage/exercise.py) must produce no prompt, claim or summary. Two accepted controls preserve useful annotations. A later change still invalidates approval. |
| 2. A revision-1 assignment was verified by only one query. | Both reads use the same domain check. `assigned-one` feeds the identical impossible row into `claim` and `check`. Both must stay unresolved without writing. Retain revision-2 recovery. |
| 3. Endpoint loss became `AlreadyUsed`. | [Watch precedence](RUNTIME.md#supervisor-stop-precedence) preserves closure and quarantine, with separate controls for local stops. The [mutation runner](checks/mutate-fourteen.py) must detect masking the terminal cause. |
| 4. A stale scan could satisfy the model. | [Cleared](FORMAL.md) detects independent omissions at retry and handoff. A fresh scan after restored HTTP lookup must block changed routing. Changes after reservation remain possible. |
| 5. Queue negotiation differed from the dated profiles. | [The peer](triage/peer.py) validates November initialization before allocating a session. July identity is optional. [Direct probes](triage/negotiation.py) distinguish missing fields, an HTTP mismatch and an unsupported version. |

## Retained v14 decisions

[API choices](API.md) · [Acceptance gates](ACCEPTANCE.md) · [Triage scenarios](triage/FINDINGS.md)

| Finding | V14 decision | Alternative and cost |
| --- | --- | --- |
| The initial approval was blind to additional effects. | Replace `withInteraction client end req use` with `withReviewed client end req useDeclaration` for reviewed work. Bind the full selected entry before entering the callback. A new scan must agree before the first invocation and each follow-up. | Local terms remain appropriate for trusted operations. A caller-owned prefetch would need its own binding to dispatch. The reviewed path costs an extra lookup and can reject a cosmetic change. |
| Identical local evidence accompanied opposite durable outcomes. | Preserve explicit journals and use a separate `queue.receipt` query against a reopened store. The response must match the stable operation, target and worker. Missing receipts stay unresolved. | A library-generated local ID cannot settle an application write across process loss. Durable identity and transactional reconciliation require service support. |
| Caller-managed scheduling overwhelmed a simple two-item refresh. | Create one `newSupervisor client` and use `supervise` for both reads and claims. Callbacks retain policy and control each renewed attempt. | Direct low-level workers remain available. Separate supervisors can still contend. Serialization limits throughput and introduces queue wait. |
| Exact schemas returned a generic mismatch. | Give reviewed callers `SchemaConflict` with side, path, expected and received JSON. Keep exact typed checks. | A projection API would require distinct input and output rules. Exhaustive `Cause` consumers need another case. |

[Fourteen.hs](checks/Fourteen.hs) checks the public surface against source and the registered package. [Six negative controls](checks/mutate-fourteen.py) must compile and fail on the specific missing offer, changed entry, changed pairing, quarantined release, rotated preparation or masked endpoint loss. A timeout alone cannot satisfy them. [Triage](triage/exercise.py) carries the workflow-level regressions. All adoption decisions remain open.

## Retained v13.2 controls

The former watch contract promised `Abandoned` whenever closure preceded publication. Seven of the ten close-first cases in the review instead returned the cause selected by the [existing checks](RUNTIME.md#handoff-failure-precedence). All ten prevented transfer and preserved the original response. V13.2 documents that behavior without changing dispatch, the public types or the formal transition system.

Run `bash check.sh --handoff-only` for the focused [public consumer](checks/Handoff.hs). It uses the checked July buyer and seller. It holds HTTP release or the promotion clock on the HTTP and stdio fixtures. Each test observes `Retiring 1` and `PendingRound` before deciding which event happens next. The owner returns before the worker is resumed except in the promotion-first controls. A pending cleanup ticket establishes endpoint closure where required. No sleeps select the winner.

| Cases | Schedule and expected observation |
| ---: | --- |
| 10 | At all three gates, seal alone gives `Abandoned`, rotation after sealing gives `ContextChanged`, and cutoff equality after sealing gives `Deadline`. A throwing HTTP release gives `ReconnectRequired`. These are the original review schedules. |
| 3 | Promote first at each gate. Observe a live choice in round one, then retain `HandedOff 1` on the parent after the child is abandoned. |
| 10 | At each gate, close the endpoint after sealing, combine endpoint closure with rotation, and combine rotation with expiry. Expect `ClosedScope`, `ContextChanged` and `Deadline` respectively. Fail HTTP release with all four other conditions present and require `ReconnectRequired`. |
| 5 | Cancel at each gate and require `Interrupted`. Throw from each promotion clock and require `ClockFailure`. Check the exception delivered to the worker and distinguish quarantined release from an already released exchange. |

The tests compare the parent watch with the current round identity, final journal, exact raw response, receipt sequence, release, endpoint cleanup and seller counter. [verify.sh](verify.sh) requires 28 distinct reports in both the source and installed runs. This July handoff policy has no November analogue. Keep the dated controls for both revisions.

## Retained v13.1 corrections

| V13 review finding | Patch | Evidence required |
| --- | --- | --- |
| November invoked tools with invalid output roots | [Client](src/Hekate/Client.hs) checks the selected output root before dispatch for text projections. | [44 schema cases](checks/thirteen.py) use both revisions, the Buyer on stdio and the public readText path on the HTTP fixture. The three invalid November roots stopped before invocation on both bindings. July accepted all three. Keep absent, object, nested and malformed controls. |
| NoStale could miss an omitted update | [Two postconditions](formal/Interaction.tla) check survivors on renewal and promotion before another grant can be issued. | [TLC](formal/check.sh) must reject omitAge as Renewed and omitPast as Advanced. Check the original two bounds and the review's four-slot configuration. |
| The 126-case runner tolerated missing results and unrelated diagnostics | [The runner](checks/thirteen.py) checks exactly one result or error, the quoted amount and text, explicit tool refusal, status and correlation. [The peer](examples/Peer.hs) prints the terminal cause when journal and outcome agree. | Across both dates an unmatched reply produces Deadline with a matching cancellation on stdio, and Uncorrelated without cancellation on HTTP. Recheck each normal response without its result, with both members, with 749 cents and, on HTTP, with a wrong status. Substitute a wrong terminal marker and an unrelated diagnostic for each mismatched-ID case. |

Each changed observation goes through the same assertion as its passing control. An unrelated exception fails the run. [verify.sh](verify.sh) checks 22 rejected observations by reason separately from the 67 implementation faults. The HTTP projection uses the controlled head/body adapter. Server tests use real loopback HTTP. No library exports or transport policies changed.

## V12 acceptance findings and retained v13 regressions

| V12 finding | Design decision | Required counterexample and control |
| --- | --- | --- |
| 1. Owner cancelled while acquiring the observer cursor could leave live authority. | Capture the first step directly. Seal the independent gate before traversing delivered children. | [Thirteen](checks/Thirteen.hs) runs ordinary and exceptional exits with concurrent readers on a checked purchase and plain calls on both bindings and dates. Saved work must produce Superseded, NotIssued and zero effects. [Boundary](checks/Boundary.hs) keeps the cursor held across exit. |
| 2. A joined worker could leave an executing flag indefinitely. | Move the claim and attempt to the admission gate. Clearing the claim also invalidates siblings. | Interrupt a parked follow-up lookup or let it fail normally. Require Awaiting 1, an offered choice, superseded old work, a fresh approval and one final effect. Hold the cursor across worker return in a separate test. |
| 3. The parent reported a handoff after closure. | Check closure at the same commit that validates context and endpoint. Deny late handoff and retain the original result. | Hold release at Retiring 1. Closure alone must report Settled with Failed Abandoned. With competing failures apply the [documented precedence](RUNTIME.md#handoff-failure-precedence). Promoting first must report HandedOff 1 with subsequent abandonment. Both have zero seller effects. |
| 4. A malformed task capability behaved like an absent path. | Check each node of the known November capability path before readiness. Reject malformed negotiation as BadDiscovery, retaining the initialization result. | [Dated peer cases](checks/thirteen.py) cover false, null and string leaves, valid required, optional, unknown, null and genuinely absent cases. July core does not apply the November negotiation. |
| 5. Text projection rejected equivalent empty shapes and accepted malformed declarations. | Recognize open empty inputs after normalization and validate the supported declaration vocabulary and values separately from mirror placement. | Test descriptions, explicit open defaults and empty property lists on both dates. Invalid required values, unknown types and nonnumeric bounds must stop before tools/call. Preserve unsupported constraints, dialect, typed refusal and unconstrained text controls. |

[Mutation tests](checks/mutate-thirteen.py) create a temporary copy that exposes a cursor holder solely to the test. The public package contains no such function. The control must finish both operations while the reader remains parked. Reintroducing either dependency must fail its own assertion. A third fault omits the lifetime test at handoff. Earlier mutation runners still cover one-shot cells, claim renewal and cleanup descent. No compiler error or unrelated assertion counts as a detection.

These regressions retain the v12 review schedules with a different synchronization point. The original probes waited for finalizers to block on the cursor. Requiring that blocked state in the repaired code would reject successful independent cleanup. Use the held-cursor test to distinguish removal of the dependency from an ordinary lucky scheduling outcome.
