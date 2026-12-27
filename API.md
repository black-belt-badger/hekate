# v14.12 callback completion

The supervisor evaluates each notification result before its next decision, including after local refusal. The host evaluates beforeIssue before reservation and onValidated before handler entry. A deferred failure follows the same path as an immediate exception. Previously published observations remain available through their watch. Public signatures are preserved.

## Public API and migration decisions

[Overview](README.md) · [Dated behavior](RUNTIME.md) · [Acceptance](ACCEPTANCE.md)

V14.11 preserves the v14 public surface. The summary in a successful `Choice` or `Declaration` detaches local tool and field names, including July follow-ups. Keeping the request or the caller’s own inputs can still retain their backing data. A supervised stop reports the [terminal cause observed after closure](RUNTIME.md#supervisor-stop-precedence). Code matching `Halted _ AlreadyUsed` should also handle endpoint loss.

V14 adds reviewed preparation and serial supervision to [Hekate](src/Hekate.hs). The [shape](src/Hekate/Shape.hs) and [host](src/Hekate/Host.hs) boundaries remain intact. Existing local-term operations and the synchronous purchase example retain their semantics. Exhaustive matches on `Cause` should handle `SchemaConflict`.

## Initial declaration review

```haskell
withReviewed :: Client s -> Integer -> Request a ->
                (Declaration -> Interaction s a -> IO b) -> IO (Either ReviewFailure b)
data Declaration = Declaration { advertised :: Offer, toolDeclaration :: Value,
                                 preparationHistory :: History }
data ReviewFailure = ReviewFailure Cause (Maybe History) (Maybe Value)
```

Use `withReviewed` when the caller must check remote terms before any invocation. The operation has an absolute monotonic cutoff including deliberation. Preparation can initialize, discover and list. It sends no business call. Unsupported private agreements on November fail before preparation. The callback receives the exact selected tool and an immutable observer history. The initial `proposal` is now present on this path. Its compact summary normalizes whitespace. Use `toolDeclaration` for exact wording, metadata and constraints. Validate untrusted descriptions before display. The client never accepts a declaration supplied by the caller as authority.

The same unique entry must be found on a new full lookup for each invocation. Any difference in parsed tool JSON, including whitespace within strings, annotations, schema, mirrors or metadata, gives `OfferChanged` or a more specific lookup failure. Object member order does not matter. Arrays retain order. Disappearance, duplicate names, rotation, changed November pairing, expiry and failed preparation all prevent an unreviewed call. Restart review explicitly to accept new terms. A freshly retrieved, equal tool can be used after a previous catalogue's cache lifetime. The latest lookup must still meet its own freshness and operation deadlines.

This checks the last observation available to the client. A remote server can change after the check or ignore its description. An application that needs stronger enforcement can require a cooperating service to validate a bilateral declaration, a conditional version or both. The queue uses a conditional update and offers a private July agreement.

## Supervised execution

```haskell
newSupervisor :: Client s -> IO (Supervisor s)
supervise :: Supervisor s -> Integer -> ReviewMode -> Request a ->
             (Turn a -> IO Consent) -> (Maybe Execution -> Watch a -> IO ()) ->
             IO (Supervised a)
data ReviewMode = LocalTerms | RemoteTerms
data Turn a = Turn { offeredChoice :: Choice, selectedTool :: Maybe Declaration,
                     priorAttempt :: Maybe Execution, retainedWatch :: Watch a }
data Consent = ApproveOnce | LimitMicros Int | DeclineHere | StopTrying
data Supervised a = NotStarted ReviewFailure | Completed History (Outcome a)
                  | Halted History Cause
```

Create one manager per client and share it. The manager serializes selection and execution. Deliberation and notification run outside its gate. Separately created supervisors or direct calls on the same connection can still contend. A wait for the gate is interruptible. It can outlast the deadline. The admitted operation rechecks time and cannot use an expired grant. There is no fairness guarantee or connection pool.

```haskell
manager <- newSupervisor client
answer <- supervise manager end RemoteTerms query decide observeAttempt
```

See [the queue policy](triage/app/Supervisor.hs) for the complete implementation. The decision callback owns review, receives a watch before dispatch and must consider `priorAttempt`. Any approval is a new grant. No attempt is automatically repeated. A callback that always approves may itself authorize repeated attempts. Triage permits at most one renewed HTTP lookup with another prompt. `DeclineHere` explicitly refuses the current choice. `StopTrying` ends the interaction and reports the cause of the last failed attempt when available. `LimitMicros` takes a positive microsecond budget per execution after admission to the supervisor. An invalid budget prevents dispatch and gives the local reason `InvalidInput`. A terminal watch can supersede that local reason.

The supervisor executes a grant synchronously. An asynchronous caller can fork the entire action, saving the watch before permitting issue. The callback receives `Just execution` when the worker returns and `Nothing` on local refusal or an elapsed worker budget. Observe the watch for the disposition. The helper inspects final state after closure when necessary. External cancellation and callback exceptions propagate through the owner finalizer. A caller can inspect its saved watch and the connection completion ticket even if the supervised action never returns. A published result can coexist with failed cleanup.

## Diagnostics and settlement

A supported but incompatible reviewed product returns `SchemaConflict side path expected actual` in `ReviewFailure`. `InputSchema` describes what the caller sends and `OutputSchema` what the caller expects back. Paths are relative to that schema. A missing side is `Nothing`. Values are JSON and can include peer-controlled text. The wire limit applies to incoming frames. Local shapes can produce larger expected values and path components. The diagnostic detaches text and object keys recursively while preserving exact values. Bound local declarations or summarize the cause before logging or retaining an unbounded collection. The first structural difference is reported in deterministic key order. Unknown or unsupported schema constructs can still produce `UnsupportedSchema`. The local-terms path retains the compact `SchemaMismatch` cause. No validation is weakened.

`Completed` includes failures and refusals. `Halted` carries the final journal and the reason for stopping. Neither a correlated reply nor an interrupted worker proves settlement. Use a stable domain ID, validate a successful receipt against the approved intent, and read by that same ID after ambiguous results. Triage verifies the ticket, worker, operation, approved title and exact next revision. Identity alone yields `assignment-found`. A read cannot prove a historical agreement. Never route a receipt lookup to the write command.

A stopped watch can surface in two ways. If closure or quarantine occurs during notification and the next snapshot has already ended, expect `Completed h (Failed cause Nothing)`. If a local stop during the next decision consults that stopped watch, expect `Halted h cause`. Match both when classifying failure. The constructor identifies the control path. Use the cause, watch and journal to decide what happened. [Paired callbacks](checks/Callbacks.hs) exercise both routes.

## Supervisor and worker

```haskell
withInteraction :: Client s -> Integer -> Request a
                -> (Interaction s a -> IO b) -> IO (Either Cause b)
snapshotAndWatch :: Interaction s a -> IO (Snapshot a, Watch a)
snapshot :: Interaction s a -> IO (Snapshot a)
watch :: Interaction s a -> IO (Watch a)
authorize :: Interaction s a -> Choice -> IO (Maybe (Work s))
execute :: Work s -> IO Execution
refuse :: Interaction s a -> Choice -> IO Refusal
observe :: Watch a -> IO (Observation a)
```

1. Use `withClient` with a single connection and an absolute monotonic cutoff from `deadlineAfter`. Entering an interaction rejects an incompatible agreement, a failed clock sample or an already expired cutoff before review. No lock is held during the callback. A deadline can expire while a person deliberates. Admission rechecks it.
2. Get the snapshot and watch together. `Snapshot history (Offered choice)` is the only actionable state. Retain the watch before dispatch. `Executing` means the caller should observe again. `Ended outcome` includes local and peer failures. Cleanup can still be pending.
3. Review the immutable application inputs, `generation`, `choiceEpoch` and any follow-up `proposal`. Local-term review precedes lookup. Remote-term review follows a separate preparation scan. For remote terms known in advance, require the matching declaration. Compare whole choices for equality. The displayed generation alone cannot identify a retry.
4. `authorize` can return several grants for one offer. Each grant is one-use and carries no editable arguments. Only one can win a given attempt. `Nothing` indicates an unavailable choice. `refuse` reports RefusedLocally, InProgress or NoLongerAvailable and performs no remote rollback.
5. The worker calls `execute` once. Updated means inspect the owner or watch for the result. Superseded covers spent or stale work. Contended means another operation holds the lane. PreflightFailed reports a restored follow-up lookup. After restoration or contention, obtain current state and make a new decision. Never infer retry permission from a transport error. Cancellation propagates.
6. On scope exit, unused authority ends. A business receipt already reserved can still lead to an effect. Keep the supervisor alive through worker exit. Read the settled history and endpoint cleanup, including any pending cleanup ticket.

```haskell
data Observation a = Observation RoundId History (RoundResult a)
data RoundResult a = PendingRound | HandedOff Int | Settled (Outcome a) | Stopped Cause
```

`RoundId` compares by operation identity and round index. `roundIndex` is for display. A retry in one round preserves its `RoundId` and changes its `Choice`. A watch reports its own round. History spans the operation and may already show a later round. Observations during execution can precede publication or final release. Retain the watch and read it again after joining the worker. No watch can resume work.

### July handoff outcomes

- If promotion wins, the parent retains `HandedOff n`. The next round was published. It still needs approval and can be abandoned when the owner leaves.
- If the owner seals admission first, no successor can be published. Once the worker settles a denied promotion, the parent reports `Settled (Failed reason (Just raw))` with the original input requirement. `Abandoned` means that the other promotion checks passed and the interaction was sealed.
- The cause follows [the order of the checks](RUNTIME.md#handoff-failure-precedence). On ordinary return the first applicable cause wins, in order of `ReconnectRequired`, `Deadline`, `ContextChanged`, `ClosedScope` and `Abandoned`. A later context rotation can therefore yield `ContextChanged` even if the owner exited earlier. Use the round result to establish whether a handoff happened. The cause alone cannot establish event order or permission to retry.
- A synchronous exception from the promotion clock records `ClockFailure`. External interruption during retirement records `Interrupted`. In both cases the exception propagates. Inspect the watch and endpoint cleanup separately, including any pending cleanup ticket.

This rule applies to an already proposed July continuation in `Retiring n`. A completed answer survives final release failure. November has no such promotion step.

## Purchase example

```haskell
preparePurchase :: Client s -> Integer -> Basket -> IO (Purchase s, PurchaseView)
purchaseId :: PurchaseView -> OrderId
runPurchase :: Purchase s -> (Review -> IO Approval) -> IO (Maybe Resolution)
pollPurchase :: PurchaseView -> IO (Maybe Resolution)
```

[Checkout](examples/Checkout.hs) allocates identity and view before starting. The supervisor owns the view. A second run returns Nothing. A poll returns Nothing while unresolved. The runner installs the current watch before every decision. On exceptional exit it recovers any publication after the interaction finalizer and propagates the exception. A killed worker need never return a resolution to its caller. The view survives the client scope in memory.

A matching amount and currency yield Confirmed. A seller error yields SellerRefused. A local rejection yields DeclinedByBuyer. For failures inspect effectEvidence across the journal. NotIssued maps to FailedBeforeIssue, PossiblyIssued to Uncertain and Correlated to Reconcile, including a failed lookup after an earlier correlated round. Unavailable covers failures before a usable observation. Preserve raw evidence when available. Busy and restored lookup failures use the post-exit journal. Confirmation and Quarantined ReleaseInterrupted can coexist. Process loss requires a separate durable reconciliation design.

## Definitions and projections

```haskell
request :: NFData a => Definition i o -> i -> (o -> Either Text a) -> Request a
readText :: Text -> Record i -> i -> Either Text (Request [Text])
requiring :: VendorKey -> Value -> Value -> Request a -> Either Text (Request a)
```

- Use `structured` with matching products and a domain decoder for typed results. Use `display` for an exact text-only publication or an exact request. Keep field names explicit with `textField`, `numberField` and `combine` or derive a product through `record`.
- `readText "shop.hours" noArguments ()` projects supported text blocks. It admits the closed empty product and the unconstrained open object for zero arguments, including descriptions, titles, explicitly empty properties or required lists and explicit additionalProperties true. The projection checks the supported output declaration fragment, including property schemas, valid type names, distinct required strings and numeric bounds. It tolerates a supported output schema and ignores extra structured values, even malformed extras. It makes no claim about those values. Unsupported schema constraints or dialects still fail. Use the typed path for business evidence.
- `requiring key expected supplied` opts into one July agreement. A second application, including an identical one, returns Left immediately. To choose another agreement, rebuild from the base request. The client checks the selected catalogue declaration before sending supplied metadata. An agreeing seller validates this evidence before the handler. November rejects the private agreement.

## Host lifetime and HTTP observations

The signature of `Hekate.Host.serve` is unchanged. An enclosing resource bracket may release its pool after this call unwinds. The owner waits for cooperative workers, preserving the first caller exception through shutdown. A caller timeout can therefore take longer than its nominal interval. Handlers remain responsible for their own interruptible cleanup.

An HTTP `Incoming` entity returns strict bytes or a read failure. Once a head is supplied, the runtime owns its release action. It evaluates the full field list and the entity choice and payload within the adapter exception boundary. For a reverse response it finishes the acknowledgement diagnosis before updating the journal. An expired reverse response needs only its status. A failure before an adapter returns a head can still yield `TransportLost`. The buffered adapter is suitable only when the entire exchange can be obtained together. An ordinary decoder exception becomes `BodyLost` even if the IO action returned the value lazily. Preserve the observed status, inspect `bodyIssue` independently and count a November repair on the original expired receipt once. [Runtime ordering](RUNTIME.md#november-readiness-and-recovery) covers interruption and retirement.

Adapter authors should return a usable `Incoming` or `ControlPost` with a decoded status. Acquisition now forces the constructor and status under the same guard, including the buffered path. A synchronous exception before that boundary yields `TransportLost` and creates no release obligation in the runtime. Adapters own any resources obtained before the transfer.

Use a November `Interactive` responder serially, inside its entity read. An overlapping call raises an IO exception before issue and closes further admission. It leaves the parent with `BodyLost` unless an admitted child supplies a more specific cause. `Busy` stays reserved for contention before issue. A failing callback closes further issue even when its reader catches the exception. A saved responder invoked after read closure fails locally without changing the watch. The owner joins admitted work before releasing the parent. Callbacks must cooperate with shutdown and provide their own IO bounds. See [the ordering rules](RUNTIME.md#response-ownership).

## Publishers

```haskell
data Reply o = Return o | Refuse Text
data Decision o = Finish (Reply o) | AskAgain Text
```

`H.publish revision binding ttl definition mirror handler` accepts `i -> IO (Reply o)` on both dates. `H.publishInteractive binding ttl definition mirror handler` selects July and accepts `Maybe Text -> i -> IO (Decision o)`. `H.publishChecked key terms verify` takes the same remaining arguments and selects July. Its predicate checks the request metadata against decoded input. An unsupported November interaction cannot reach handler IO through this API.

## V13.1 behavior change

The same `readText "shop.hours" noArguments ()` call now stops with `UnsupportedSchema` before dispatch if a November tool has an output schema whose root omits `type` or declares a non-object. This affects callers that relied on projecting text from an invalid November advertisement. Such peers can omit the output declaration for text-only tools or supply a valid object schema. There is no new argument, fallback, or change to July. The same choice, watch and worker semantics apply on both bindings.

## Changes from v12

- A worker that finishes a restored lookup relinquishes the claim and renews the attempt before exit, independently of any snapshot reader. A matching refusal while work is claimed returns InProgress. Work already issued can still settle.
- November initialization returns BadDiscovery with the declaration for an ill-typed tasks, requests, tools or call node on the recognized capability path. No ready notification or business request follows that failure. An absent path still disables task support. July keeps the extension opaque.
- A text consumer that previously ignored an invalid output declaration can receive UnsupportedSchema before invocation. A reader requiring structured evidence must keep using the exact typed path. No compatibility shim silently downgrades a malformed capability.

## Breaking choices awaiting adoption

| Prior call or behavior | Proposed replacement and benefit | Alternative and cost |
| --- | --- | --- |
| `checkout client end basket decide` | Prepare, retain view, run once. Recover a published answer after cancellation. | A callback alone is shorter but loses evidence when its thread dies. Applications now own a view. |
| Separate snapshot and unlabelled watch | `snapshotAndWatch` and identified observations prevent round confusion. | A watch per operation is simpler but loses handoff attribution. Update pattern matches. |
| Reuse an equal offer after lookup failure | Re-read and approve the fresh Choice. This bounds stale authority. | Reserving at authorization would require explicit return of unused grants. Extra approval is intentional. |
| Nested `requiring` silently replaces terms | Handle Either before review. No implicit weakening. | A requirement set needs composition and size rules. Multi-agreement requests stay unsupported. |
| `publish rev ... handler` returning Decision | Return Reply or select a July interactive constructor. Impossible November decisions fail compilation. | A revision-indexed GADT would add type parameters across ordinary publishers. Update handler arity and constructors. |
| Exact display for every text reader | Opt into readText without relaxing typed products. | A general schema/subtyping engine would widen the validation surface. Consumers choose which evidence matters. |

These are private design proposals. Marek’s adoption decision remains open. There is no demo migration or compatibility shim.
