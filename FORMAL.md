# Formal verification

The ten bounded models produce 180 expected outcomes. In history.sh each new property runs on the original relation and against a separate changed transition. SuccessfulImport checks the recorded success. DatedImportEnabled checks availability through NextA. StableCallbacks freezes completed results, checks publication against the prior state and preserves the published ticket. CanFinish checks enabledness. Eventual completion requires cooperative callbacks and a scheduling fairness assumption.

## Shutdown schedule coverage in v14.14

For each completion order and each combination of release, stop and disposal results, [the history runner](formal/history.sh) asks TLC for a counterexample to [ScheduleAbsent](formal/ShutdownSchedule.tla). It checks the four actions in the trace and their arguments. Publication must contain the selected results. All 16 witnesses are required.

The [negative control](formal/MissingSchedules.diff) suppresses a successful release after a failed stop. The same checker must report exactly the two missing schedules, one for each disposal result. The ordinary safety checks and the all-failed witness continue to run.

## v14.12 verification

Run bash formal/history.sh with a fresh output directory. The five History configurations assert declaration identity at inspection, dated import, sticky overlap, stable response status and ticket publication from observed callback results. Each recorded transition change must fail its assigned action property. Shutdown.tla separately models stop concurrent with release, the disposal barrier and the final ticket. The failing NoOverlapDone witness must reach publication after overlapping failures. These bounded models assume cooperative callbacks.

## V14.11 reviewed interactions

[Reviewed.tla](formal/Reviewed.tla) extends [Interaction.tla](formal/Interaction.tla). Both were checked before the prototype was changed. The new specification composes the original grant, reservation, rotation, seal, handoff, claim and join actions with a catalogue and a supervisory decision. The low-level local-terms path keeps its original model.

## V14.11 obligations

We checked 160 configurations before changing the executable. The nine runners cover Interaction 17, Reviewed 31, Admission 27, Intake 14, Delivery 14, Owner 15, Receipt 13, Response 18 and Cleanup 11. Counts include deliberate failures and reachability witnesses. Every negative run checks its expected diagnostic.

### Cleanup and completion

[Cleanup](formal/Cleanup.tla) follows one acquired parent on either date, or a November parent or reverse 404. The reverse route retires the child first. The model chooses a direct or deferred success or a raised or deferred failure for every release, stop and disposal. It retains the raw results separately from the classification under test. `Recorded` and `Quarantine` constrain the journal and connection. `NoTraffic` blocks both repair and later use after a failed release. `CanUse` preserves the successful paths in this cooperative fixture.

`InOrder` constrains retirement, stop and disposal. `Delivered` requires a ticket exactly at completion. `Exact` derives the disposition and quarantine from the raw inputs. `AllModes` checks every input through the actual transition relation and `Advances` requires an enabled next phase before completion. The [runner](formal/cleanup.sh) checks 1,072 states, seven faulty variants and three witnesses. The 448 terminal combinations comprise three routes with three callback results each and one with four, giving `3 × 4³ + 4⁴`. The model assumes cooperating callbacks and a successful repair when permitted. It abstracts the grace timer, scheduling, external interrupts and evaluation itself. [CleanupBoundary](checks/CleanupBoundary.hs) checks actual Haskell exceptions, including a reader interruption and an exceptional client exit.

### Response admission and settlement

[Response](formal/Response.tla) starts after a single possible business issue. An eager or deferred missing head ends with transport loss and no parent release. A usable head admits a body. November permits up to two serial admissions in this projection, with admission order serving as local identity. July permits none. A separate adapter completion trace is compared with the ordered journal. The implementation uses a single active slot, so a second call cannot displace the admitted child. The eight-child limit, raw ping IDs and concrete release order are checked separately in [ReplyScope](checks/ReplyScope.hs).

`BeforeSettlement` requires zero parent releases before the final phase. Releasing at close with child 1 active fails at state 4. `JoinFrozen` fixes the admission count and the sticky overlap flag on entry to joining and until settlement. Marking a saved callback as a new overlap fails at state 5. The admitted child can still finish and publish its own diagnosis. [JoinLate](checks/ReplyScope.hs) calls a saved responder only while the parent is blocked joining child 1.

`Closed` prevents new admissions once the read has ended. `Stable` freezes the settled state. `Joined` forbids return with active work. `Attributed` compares each control with the actual completion, including the absence of child retirement when no head was acquired. `StopOnError` prevents another issue after a failed child. `Verdict` gives that child precedence over a concurrent rejection. Here `busy` represents a reader overlap, which maps to `BodyLost` on the public API. `noHead` maps to `TransportLost`. `Available` checks admission, overlap, completion and close through the full transition relation. The model abstracts exception delivery, the clock and the service's HTTP session store.

The [runner](formal/response.sh) checks 170 generated and 92 distinct states, twelve named faults and five positive traces. Witnesses include two serial successes, a rejected overlap, expiry winning over overlap, close while the second child is active and a deferred July acquisition failure. [Head](checks/Head.hs) checks the buffered, direct and reverse acquisition paths using the installed package.

### Retained models and stronger assertions

`EnterScope` requires both teardown causes through `NextO` with the worker unchanged, including the original caller trigger after delivery. Removing either trigger fails at state 3. `KeepRead` freezes delivery and diagnosis outside a read. Swapping the second successful read with wrong media and recomputing the matching diagnosis during retirement fails at state 6, even though the pair is internally consistent. `FirstRecord` checks the first receipt against delivery and `KeepFirst` protects it on all later transitions. Rewriting the first field failure on a second short read is detected at state 5. An independent input domain catches a missing media outcome in the initial state. The Owner and Receipt runners check exact generated and distinct counts and the contents of the witness traces.

- [Owner](formal/Owner.tla) composes Delivery with a caller and at most two further interruptions. `NoEscape`, `FirstKept` and `Rethrown` constrain exit and exception identity. `CanDeliverO`, `CanReleaseO` and `CanJoinO` require the corresponding worker step through `NextO`, with the caller unchanged. Both release outcomes must remain available. `OwnerLive` permits quiescence only outside the scope. The [runner](formal/owner.sh) covers 904 states, ten faults and four witnesses. Removing release after two interruptions during shutdown must specifically violate `CanReleaseO`. Removing delivery, one release outcome or join must also be detected.
- [Receipt](formal/Receipt.tla) projects one issued HTTP request and the second 404 during a possible November repair. `ExactIssue` independently maps all eight modes at each read, including a deferred field, wrong media and a short entity. `ReleaseOrder` checks zero releases before the first retirement, one on entry to repair and through the second read, and one per modeled entity at exit. `AllReads` requires all modes to remain available. The [runner](formal/receipt.sh) covers 170 states, eight faults and four witnesses. Batching releases must violate `ReleaseOrder` and treating a short read as success must violate `ExactIssue`. Handshake success is abstracted into Repair. [The executable check](checks/Repair.hs) tracks the handshake and each response separately. Competing faults, reverse clock provenance, protocol deadlines and noncooperative callbacks are outside this model.
- [Admission](formal/Admission.tla) keeps its local readiness check. `ReadyViaNext` now also requires the immediate successor through `NextA` in every Starting state. `skipReady` blocks just the valid dispatch after a November level initialization and fails at state 2.
- [Reviewed](formal/Reviewed.tla) adds `CanChangeIssued` through `NextR`. The `freezeIssued` control fails at state 6. `NoLateChange` is now a deliberately false action property. Its counterexample must move from a matching Issued state to a different remote value while keeping the reservation, binding and sample fixed. A change before issue cannot supply that edge. The four normal bounds retain their state counts. The current total is fourteen fault checks and thirteen witnesses.

These projections are finite. Enabledness does not guarantee scheduling. The correspondence to actual GHC exception delivery, field parsing, byte accounting and SQLite is manual. [The acceptance matrix](ACCEPTANCE.md) requires independent executable observations of those boundaries.

## Stop ownership and release

[Delivery](formal/Delivery.tla) projects one live job, up to two recognized notices and a shutdown. Reply suppression, queued delivery, actual interruption, resource release and join are separate steps. The [runner](formal/delivery.sh) exhausts 70 states. Ownership persists across reader retirement. At most one interrupt reaches the job. A queued send remains enabled, either release result remains possible, and joining requires a terminal release. A failed release must be reported. No later stop changes a committed reply.

Eight injected faults cover second sends from either source, absent or orphaned delivery, a blocked send, premature join, hidden failure and retraction. Five ordered witnesses cover repeat or shutdown during release, teardown with delivery still queued, failed release after a repeat, and two notices after commitment. In [the implementation](src/Hekate/Stdio.hs) the sender owns the interrupt, its completion cell acknowledges delivery, and the worker has its own join barrier. [Booking](checks/Booking.hs) pauses a real handler and observes the sender before terminating the reader.

Delivery abstracts away date-specific recognition, normal handler completion racing a send, write failure, unrelated jobs and scheduler fairness. The committed branch assumes successful release. It covers the cancellation decision at commitment. Teardown of blocked output is separate. This finite projection and Intake have a manual correspondence with the code.

## Stdio intake and worker validation

[In the intake model](formal/Intake.tla), one call can arrive before readiness, on the active November pairing, during replacement or directly on July. Separate `Receive`, `Validate`, `Apply` and `Commit` transitions let the reader advance while a worker is pending. One expiry and replacement can intervene. The injected late check reproduces the old trace in five states. A call arrives in Starting, readiness arrives next, a delayed check sees Active and the effect occurs. `Ordered` rejects this trace. `SamePair` separately rejects a worker validated against a replacement generation.

The [normal configuration](formal/Intake.cfg) exhausted 214 distinct states. Eight invariants and five action properties cover intake, worker eligibility, cancellation availability, suppression and terminal stability. A cooperative job can be cancelled after an effect but before reply commitment. The effect remains visible. Cancellation after commitment leaves the outcome intact. An opaque notification token is independent of request token validation. The [runner](formal/intake.sh) requires eight named faults and five witnesses. Early refusal must precede validation, replacement must be active at validation, and an effect may precede cancellation. For each date a different ID must be observed before commitment. `CanFinish` requires an enabled effect and then an enabled commit for every eligible running job. The stranded-job and missing-July variants both fail that check. Availability does not imply eventual scheduling.

This model checks one job and one notification at a time. It abstracts the queue limit, cancellation latency and the bytes on the stream. It does not impose fairness on the scheduler or prove that handler effects can be rolled back. [The direct intake test](checks/Intake.hs) holds the returned action across a state change. [The installed host](checks/readiness.py) separately checks actual frame order and handler effects.

## Admission and recovery across writers

[Admission.tla](formal/Admission.tla) extends `Reviewed`. The [additional runner](formal/admission.sh) checks a service projection of one matching intent, including direct writes, a pre-existing ticket and a July offer left by a previous version. The model fixes the scheduling variables at their initial values and reuses `Check` for an uncertain commit. `SpecR` still explores client scheduling separately. This separation avoids treating the Haskell caller's approval checks as assumptions about another writer.

Before editing the executable, we checked all nine models. The service projection separates November `init`, `starting` and `claim`. A malformed readiness notification leaves the service in `starting`. July starts at `claim` and never uses readiness.

Each field has 16 representative encodings. Each pair gives compact JSON bytes including quotes and the count of short escapes that grow by four bytes on lookup. A 4,096-byte envelope allowance leaves 61,440 bytes in a 65,536-byte frame. Independent row limits cover the compact initial row and the compact successor. With a 16-byte ASCII title, single-digit revision and eventual worker Ada, the initial row adds 79 bytes to the quoted ticket. The successor adds 80 to the sum of both quoted keys. The executable measures each actual encoded row.

| Required property | Evidence |
| --- | --- |
| New tickets can be looked up and returned | `ImportSafe` checks the charged key. `InitialSafe` independently requires at most 61,361 compact ticket bytes in this projection. `ImportEnabled` excludes refusing all admissible imports. |
| Offers and commits fit | `OfferSafe` and `CommitSafe` check each key. `RowSafe` checks the sum independently of `BudgetOK`. Legacy offers are checked before consumption. `ReadEnabled` requires a possible receipt check after an uncertain commit. |
| Correct dated validation | `ProfileSafe` compares `Valid` to a separate date table. November accepts an opaque level field. July rejects unrecognized levels. Both reject malformed tokens and null metadata on requests. `ReadySafe` and `ReadyEnabled` protect invalid and valid readiness separately. |
| Positive dispatch | `RequestExact` asks whether `NextA` enables the appropriate successor for each of the four metadata classes at every writable stage. Its independent eligibility table combines the profile, both read budgets and the row bound. `NoBypass` forbids moving past Starting without readiness. |
| Rejections preserve state | `MetadataSafe` and `RejectionSafe` use independent eligibility conditions, without calling `Accept`. `Once` prevents returning to a writable stage. A spent rejected offer violates both action properties, so that control checks preservation first. |
| Receipt classification | Retain `ReceiptResult`, `Verified`, `MissingIsUnresolved` and `LookupBeforeVerification`. The earlier model explores absent observations. |

TLC explored 15,554 distinct states with no pending states. The [configuration](formal/Admission.cfg) checks 18 invariants and five action properties. `BothReturns` requires both accepted and lost replies for each eligible write. `Classify` verifies the resulting knowledge and `AllReads` checks every supported receipt outcome. Removing either reply path must fail `BothReturns`. Eighteen injected faults must each violate their named assertion. In particular, rejecting all opaque logging levels at dispatch must violate `RequestExact` on November, even if `Valid` is unchanged. An early submission must violate `NoBypass`. For older mutations with overlapping failures the runner omits `RequestExact` only in their negative configurations so the original, more specific diagnostic remains observable. The normal run and all witnesses check every property. Eight false invariants must produce actual witnesses. New witnesses cover an exact initial row, recovery after invalid readiness and a verified July assignment after two refusals with both lookup charges and the successor all at 61,440 bytes. See the [regression runner](formal/admission.sh).

The conditional read guarantee is an enabled transition. It does not force a network response. Concrete escaping, metadata parsing, argument limits, SQLite transactions and restart behavior require executable tests. The model excludes concurrent writers, token expiry and offers for different intents. No automated refinement proof connects these models to the services.

## Additional obligations

| Model | Runtime correspondence |
| --- | --- |
| `Inspect` binds one valid declaration before `GrantR`. `Known` and `Compatible` exclude blind grants and invalid bindings. | [selectTool](src/Hekate/Client.hs) reuses the bounded resolver without sending a business request. [withReviewed](src/Hekate.hs) creates a fresh bound interaction after selection. |
| `Change` can replace a remote declaration at any time. `Sample` stores the last observed value. `BoundAtIssue` compares that sample to the binding at reservation. `ResetScan` discards it on retry or promotion. | The client compares the complete parsed tool declaration, context epoch and negotiated generation on a fresh scan. Admission still enforces the context and deadline. Drift after sampling remains possible. |
| `JoinedOnReturn` requires a closed, terminal interaction without a running worker when the supervisor returns. `FinishR` requires eventual return after owner exit under weak fairness. | `supervise` executes synchronously in its caller, releases the serial gate on exceptions and leaves observation with the supervisor. |
| `Lose` can leave either durable state. `NoGuess` prevents confirmation from either loss. `Verified` requires a committed effect. `OutcomeStable` preserves an accepted answer. | [Triage](triage/app/Queue.hs) checks the caller-supplied approval in a new operation. The model represents lookup evidence with four possible observations. It cannot verify the database transaction or the identity predicate. |
| `Cleared` requires an empty sample on every return to review. `BindingStays` prevents replacement of the original binding on any step. | Start preserves the empty sample and only `Sample` fills it during resolution. `Reserve` requires a matching nonempty sample. The Haskell continuation repeats selection after a restored lookup or handoff. |
| `LostStays` ties uncertain, verified and unresolved dispositions to loss. `ReturnedAnswer` requires a confirmed disposition for a returned accepted result. | These are one-way consistency checks. The model cannot decide whether a concrete queue row is a valid assignment or order competing stop reasons. |
| `NewSample` checks the source of every newly populated observation. | The retry of a follow-up must sample the current catalogue. No condition freezes it after that step. |
| `ReturnKnowledge` requires both loss outcomes to return uncertain. `LookupBeforeVerification` requires a later observation matching the approval. `ReceiptResult` distinguishes an identity or conflict from that match. | A checked receipt must agree with the original title and next revision as well as ticket, worker and operation. An identity-only read cannot settle the approval. |

## Missing receipts

`MissingIsUnresolved` requires `receipt = "absent" => settled = "unresolved"` across every round. The negative control `missingFirst` changes only the initial absent lookup to `stopped`. The runner must see exit 12 for this exact invariant. The false invariant `NoMissingFirst` separately witnesses that the original machine can reach an absent, unresolved observation before any handoff. The older `NoLostBeforeFollow` still covers later rounds. A lost reply remains uncertain before lookup. Neither an empty read nor a transport failure grants authority to repeat the write.

This adds one fault and one witness, bringing the earlier total to thirteen of each. The model still abstracts a single lookup. Reachability of a usable physical receipt depends on concrete byte accounting, input representation and storage. [The queue checks](triage/roundtrip.py) cover those boundaries separately.

## Model-first results

The [reviewed runner](formal/reviewed.sh) checks 25 state invariants, four action properties and five progress branches. TLC exhausted every queue before the implementation changed. Bounds are listed as slots, follow-ups and restorations per round.

| Bounds | Distinct states |
| --- | ---: |
| 2, 1, 1 | 40,140 |
| 3, 1, 1 | 160,308 |
| 1, 3, 2 | 25,728 |
| 2, 2, 2 | 105,240 |

The six older faults `blind`, `schema`, `drift`, `early`, `assume` and `wrongReceipt` still violate their named invariants. `keepRetry` omits clearing during restoration and fails `Cleared` at state 7. `keepHandoff` independently omits clearing during promotion and fails the same invariant at state 8. Merely comparing values at reservation could miss both omissions. Those controls require exit 12 and the intended invariant.

The three mutations that survived v14.1 now require exit 13 and the named action violation. `cached` takes the old binding only when both round and retry are positive. `NewSample` rejects it. `guess` reports verification directly on loss after commit and `silent` stops after a lost follow-up. `ReturnKnowledge` rejects both. A fourth fault, `weak`, treats identity alone as verification and must violate `ReceiptResult`. A timeout, compilation failure or unrelated violation fails the runner.

Six false invariants and one false action property witness a changed sample after retry, a changed sample after handoff, a remote change after reservation, verified and unresolved losses, rejection of a changed sample and success after restoration. Five additional witnesses cover divergence on a restored follow-up, both losses after a handoff, conflicting evidence and identity alone. These establish reachability. They do not guarantee that any peer will respond.

Neither remote stability between scan and invocation nor an atomic check-and-execute protocol is assumed. The finite state space uses two compatible declarations and one incompatible class. It abstracts data values, deadlines, memory, transport, session recovery, simultaneous clients and the shared supervisor queue. The check of `FinishR` starts after scope exit. There is no fairness assumption on users approving, servers replying or applications performing a later receipt lookup. Preflight abstracts away the failure reason and allows more restorations than the runtime. No proof connects the abstract observation to a physical read or establishes honesty of a remote receipt. The connection and SQLite behavior are exercised separately in the executable tests.

## Original model and retained obligations

The [specification](formal/Interaction.tla), [bounds](formal/Interaction.cfg) and [verifier](formal/check.sh) were run before implementation. The model describes a single interaction. Its observable transitions include exit initiation, sealing, abandonment, worker return, claim release, logical join, retry, business reservation, handoff and result preservation. V12 combined some of these events in ways that excluded real cancellation failures.

## V13.2 observation boundary

The original interaction model and bounds are unchanged. `HandoffOpen` and `HandoffPinned` exclude promotion after sealing or rotation. Denial collapses to `Stopped`. The model has no ordered failure causes, clock or endpoint state. The [public consumer](checks/Handoff.hs) checks the [runtime precedence](RUNTIME.md#handoff-failure-precedence) and evidence retention separately.

## V13.1 grant invalidation

NoStale can detect a worker spending a grant already labeled old. By itself it cannot catch a missed label change. Two state predicates now inspect all slots before Join allows another grant.

- **Renewed** requires no current sibling in a released, restored review. Holding jobs fixed at ReleaseClaim (omitAge) fails this invariant in state 6 after two grants, one start and a failed lookup.
- **Advanced** allows only empty or past slots in a new round during return and release. Holding jobs fixed at Promote (omitPast) fails in state 7, immediately after the handoff. This also covers a worker that has yet to release its claim.

These predicates inspect the post-transition state without using the stale-consumption event. The normal transition relation is unchanged. The two faults select separate test configurations. Both negative controls require TLC exit 12 and the named invariant.

## Retained v13 model

- Leave starts unwinding. Seal and InterruptExit close admission before Exit can report the owner gone. Reservation and promotion inspect the sealed bit independently. Already reserved work may finish after closure. Exit discards an unused review.
- A claim remains active while a worker is returning. Failed preflight can restore the operation journal before ReleaseClaim renews permission. InterruptReturn must also release the claim. Join means the worker is done changing this interaction. A joined worker cannot own the claim. It need not have returned control to the caller yet.
- Promote records violations at the instant of handoff, independently of any later issue. Closing before promotion denies it. Rotation before promotion denies it too. Stopping or denying a handoff collapses the application-specific reason into Stopped.
- Grant slots classify tickets as current, stale within a round, from an older round, or absent. The checks depend on equality and round membership, never numerical distance. The model uses a bounded retry counter. One currently executing worker is abstracted by a phase and a claim. This is a finite abstraction of concurrent owners and observers, with no scheduler or queue lengths.

## Obligations and results

| Group | Formula or observation |
| --- | --- |
| Authority | NoStale, NoLate, Pinned and UniqueIssue exclude use of an old attempt, business admission after sealing or exit, changed context and duplicate reservation. |
| Grant invalidation | Renewed checks restoration. Advanced checks promotion. |
| Finalization | ExitSealed and JoinedIdle require the gate closed when the owner is gone and the running claim cleared after join. Coherent connects worker phase, claim, receipt and cleanup. |
| Handoff | HandoffOpen and HandoffPinned forbid promotion after sealing or rotation. |
| Result | Preserved keeps a published answer through ordinary and interrupted release. |
| Progress | Every claim eventually clears, a sealed interaction reaches terminal state, a leaving owner exits and a returning worker becomes idle. |

TLC explored **12,532 distinct states** at depth 44 with two slots, three follow-ups and two retry restorations per round. With three slots, three follow-ups and four restorations it explored **102,640 distinct states** at depth 55. With four slots, three follow-ups and two restorations it explored **237,964 distinct states** at depth 46. All three queues emptied with twelve invariants and four progress branches. Counts are descriptive. The four progress branches use weak fairness of Advance. This assumes cooperative progress of an enabled transition. No fairness is required from a human reviewer. Terminal stuttering is permitted, so the configuration disables deadlock diagnostics. A blocked foreign call, process loss and absolute time bounds are outside this model.

The verifier expects a particular invariant violation and exit code 12 for each of ten injected faults. The two omission tests above complement eight faults that allow stale grants, late issue, rotated issue, dropped results, interrupted seal, stranded claim, late handoff and rotated handoff. Three independent false invariants require positive witness traces. NoSuccess must be refuted by a final-round completion after retry with interrupted release and a joined worker. NoRecovery must be refuted by an actionable restored review. NoDrain must be refuted by publication after sealing for a previously issued call. Disabling Issue must remove the success trace. This guards against a vacuous pass when no call can complete.

## Manual implementation correspondence

| Model | Prototype |
| --- | --- |
| Grant and Start | [Hekate](src/Hekate.hs) compares opaque choices, consumes one Work cell and claims a matching attempt under the operation gate. |
| Leave, Seal, Exit | The bracket captures the first step. [Admission](src/Hekate/Attempt.hs) seals before sweeping. No cursor lock is acquired by retirement. |
| ReleaseClaim, InterruptReturn, Join | The masked finalizer renews the attempt and clears the running claim together. A closed owner causes another local sweep. The model merges the last private actions before join. |
| Issue, Ask, Promote | [Attempt](src/Hekate/Attempt.hs) and [Client](src/Hekate/Client.hs) reserve or commit under context, endpoint and interaction gates. The public watch records a handoff only after acceptance. |
| Publish and Release | Outcome publication precedes release. Checked results and cleanup evidence remain separately observable. |

This mapping is manual. TLC checks a finite transition system with fingerprinting. There is no mechanized proof that the Haskell implementation refines it. In particular the runtime must justify that no stalled reader holds the admission gate. [Lock contention tests](checks/Boundary.hs) and the [public stress tests](checks/Thirteen.hs) exercise that assumption.

## Reproduce

Use Java 21 and the [official TLA+ v1.8.0 release](https://github.com/tlaplus/tlaplus/releases/tag/v1.8.0). The script checks the jar SHA-256, saves every configuration and log and runs in a temporary directory.

```bash
export TLA2TOOLS=/absolute/path/to/tla2tools.jar
out=$(mktemp -d)
bash formal/check.sh "$out/model"
bash formal/reviewed.sh "$out/extended"
bash formal/admission.sh "$out/admission"
bash formal/intake.sh "$out/intake"
bash formal/delivery.sh "$out/delivery"
bash formal/owner.sh "$out/owner"
bash formal/receipt.sh "$out/receipt"
bash formal/response.sh "$out/response"
bash formal/cleanup.sh "$out/cleanup"
bash formal/history.sh "$out/history"
```

The [full verifier](verify.sh) repeats this stage on a hashed snapshot before running any executable checks.
