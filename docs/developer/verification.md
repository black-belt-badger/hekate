# Verification map

Run `./tools/verify-release verify` at the root after the [Linux prerequisites](../../CONTRIBUTING.md).
Use [the reviewer brief](../../.agents/agents/reviewer.md) for frozen inputs and hosted evidence.
The verifier snapshots tracked and new source files, checks their hashes,
and checks the tag commit. See `summary.txt`, `run.log` and `source.sha256`
in the printed external directory. The default worker counts are
`BUILD_JOBS=2 MODEL_JOBS=2 EXEC_JOBS=2`. Each may be 1. Each JVM uses one TLC
worker with up to 2 GiB heap and two visible processors. The model pool must
finish successfully before any executable tests. Individual model deadlines
range from 60 to 240 seconds. The family limit is 30 minutes. Each executable
runner has one hour, with shorter per-probe limits in the scripts.
Bootstrap has 90 minutes, the model stage 120 minutes, fast tests 20 minutes,
controls and package checks 30 minutes each and the executable pool 180 minutes.
The outer CI job deadline is 300 minutes. Timeouts fail the run.

[The Linux deadline supervisor](../../tools/verification/deadline.py) gives each stage,
family and mutation trial a separate session and temporary directory.
At the deadline it signals the process group, allows two seconds for cleanup
and escalates to KILL. It acts as a child subreaper and uses Linux procfs
to stop and wait for any remaining descendants, including nested groups
created by GNU timeout, before deleting temporary files. This requires
read access to `/proc/thread-self/children`. On SIGINT or SIGTERM the driver
waits for the stage to stop, removes its snapshot and records exit 130 or
143 in `summary.txt` even if the console reader disconnects or stops reading.

Each stage writes output and deadline diagnostics directly to `STAGE.log`.
The driver appends that log to `run.log` when the stage stops. Console output
is best effort. Progress messages have a 250 ms limit and the driver stops
and reaps the process following the log without waiting for the reader.
Use the evidence files for complete output. When running the supervisor
separately, redirect stderr to a file to retain diagnostics on timeout.

Each run records the tested revision, worker counts and elapsed time in
`summary.txt`. Consult `versions.txt` and the source manifest alongside it.

## Model correspondence

The [model inputs](formal/tla) match `import-v14.14` byte for byte. The ten
runner scripts differ from their imported versions only in the SHA-256
checksum they require for the TLC JAR.
[The outcome index](../../tools/verification/models.tsv) records all 180 tag outcomes with
their exact required message and relative trace under the family directory.
The verifier requires the same outcomes in order, preserving each named
property violation or missing witness check. See `FAMILY-model.log` for the
commands and `FAMILY/CASE.log` for TLC output. Full traces remain available
when the gate fails.

| Tag script under formal | Outcomes | Candidate evidence directory | Coverage |
| --- | ---: | --- | --- |
| check.sh | 17 | check | Interaction bounds, retry, closure, removed success |
| reviewed.sh | 31 | reviewed | Sample changes, approval, loss and receipt knowledge |
| admission.sh | 27 | admission | Dated import, offers, commits and metadata |
| intake.sh | 14 | intake | Readiness, pairing and cancellation |
| delivery.sh | 14 | delivery | Stop delivery, commitment and join |
| owner.sh | 15 | owner | Repeated interruption and release |
| receipt.sh | 13 | receipt | Head preservation and ordered body evidence |
| response.sh | 18 | response | Overlap, reply gate and join |
| cleanup.sh | 11 | cleanup | Deferred failures, quarantine and ticket |
| history.sh | 20 | history | Composed transitions, mutations and shutdown |

[Shutdown](formal/tla/history.sh) requires each ordering of stop and release,
both outcomes for each and both disposal outcomes, then publication of the
exact ticket. `shutdown.tsv` compares these 16 rows with the missing-schedules
control. Inspect `history/schedules/` and `history/schedules-control/`. Only
stop-first, release OK, stop failed can disappear, once per disposal outcome.
See [model limitations and manual correspondence](formal/README.md).

## Quint parity gate

Refs #8. TLC remains authoritative. The Linux job runs both suites before
executable regressions. Use the root command above with a new external
evidence directory. Bootstrap pins the Node distribution and npm, then
installs the [locked Quint dependencies](../../tools/verification/quint/package-lock.json)
with scripts disabled. The CLI typechecks each [Quint module](formal/quint)
and writes typed JSON. The [finite backend](../../tools/verification/quint/ir.py)
evaluates those definitions directly in Python. Its pin is the tested source
manifest, including the operator implementation, traversal and comparison.
There is no solver service, simulator, sample limit, depth cutoff, second
JVM or translation to TLC on this path. Each typecheck has 120 seconds.
Quint collection has one hour including compilation. Comparison and
artifact controls have ten minutes each. Allow 4 GiB for collection.
Each instance is discarded before the next traversal. The largest pilot has
237,964 states. During the graphs stage allow space for one TLC DOT dump at a time.

### Oracle and evidence

The comparison base is `1416779d15bd5c4c035f8369939a133eb3573df0`.
Run its unmodified `./tools/verify-release verify` into fresh external
evidence to reproduce the original gate. The original model paths start
at `import-v14.14:formal/`. Inspect the ten checksum-only differences with
`git diff import-v14.14:formal 1416779:docs/developer/formal/tla`.
The index still matches `git show dcde283:scripts/models.tsv` byte for byte.
The base includes the corrected JAR digest. The driver applies that one
normalization to a disposable tag copy and compares every file.

[Capture](../../tools/verification/quint/capture/java) runs inside the existing
timeouts. It records the actual command, configuration after the runner's
edits, module digests after patching, elapsed seconds, exit and log digest
beside each raw TLC log. [Inventory](../../tools/verification/quint/cases.py)
matches patch outputs by content and pins the normalized ordered inputs.
To reproduce the pin from a clean base, run its ten scripts with the capture
directory first on PATH and HEKATE_JAVA pointing to the real Java binary.
Copy the original outcome index alongside the family directories.
From the comparison revision, run `python3 -B -m tools.verification.quint.cases BASE_EVIDENCE`
and compare stdout with [instances.tsv](../../tools/verification/quint/instances.tsv).
It stores the effective command parameters, patch and changed lines relative
to the model's original configuration. Empty replacements remove a line.
The decoded plan and the actual TLC captures must independently match the
same frozen input fingerprint. This lets Quint run every case after an early
TLC failure. No Quint result supplies an identity or obligation.

- `model-inputs/` contains both sources, the original rows, frozen plan,
  [safety translations](formal/README.md#safety-definitions), graph certificates
  and lock before bootstrap. `cases.json` expands those rows to 210 configurations,
  including the 32 individual schedule queries. The module hashes identify
  the finite domains, and constants record every numeric bound and fault.
- `comparison.json` has the original 180 rows in order. The last two have
  16 children each. A witness requires an actual counterexample to its
  named absence check. An injected error must violate its specified property.
  Successful universal checks and missing witnesses require queue exhaustion.
  TLC stops at a counterexample. Other configured properties in that invocation
  are marked stopped. Its full original safety and temporal runs are mandatory.
- `quint/ir/` retains the sources, typed IR and compiler diagnostics.
  `quint/results/` holds the independent checks and first counterexamples.
  Identical transition systems share one traversal across property sets.
  Seconds for such cases refer to that shared run. See `quint.log` for timings.
  The graphs stage regenerates all 151 labelled graph certificates from TLC.
  Its output in `tlc-graphs/graphs.json` must match the pinned inventory.
  Every Quint case must match its TLC certificate, including cases where
  the original property run stops at its first counterexample.
  The replay checks initial membership, every labelled successor and the final
  predicate. Two valid existential traces may differ.
- `quint/controls.json` records rejected evidence. The missing-conjunct control
  reruns the default Interaction check without Returning while keeping all
  180 row identities and outcomes. Inspect the reported configuration and
  clause. Two substitutions keep the names but replace Returning with
  Claimed or change just the response of FinishR. Also inspect the changed
  ticket, reversed action, lost witness,
  stale trace, wrong property, split fairness and unproved swap controls.
  Separate controls remove each StableCallbacks conjunct in turn and
  replace Order, Record and CanFinish with true under their original names.
  Errors, unknowns, unsupported operators, absent evidence and timeouts fail.
  The [artifact controls](../../tools/verification/quint/test_evidence.py)
  exercise changes to inputs, typed IR, compiler logs, controls and coverage
  counts, a discrepancy and failures of both engines on disposable copies.
  They also typecheck fresh substitutions for Order, Record, StableCallbacks
  and Receipt's Expired helper. A separate control blocks November expiry
  after suppression with opaqueToken. It preserves 214 reachable states in
  intake/none but removes three labelled transitions, which must fail comparison. The 180 row identities and observed outcomes
  survive each substitution. Comparison must still reject the named check.

The driver waits for both suites, even when a family or engine fails.
The separate comparison stage reads both sets of raw files and records
`passed`, `failed` or `unavailable` for every case and schedule group.
A missing observation cannot prove unreachability. Inspect `models.log`,
`quint.log`, `comparison.log`, `comparison.json` and `quint/failure.json`
on failure. A failed stage or case stops verification before executable checks.

### Replay and hosted acceptance

After bootstrap, set `EVIDENCE` to a new absolute external path and use
the same tool, cache and temporary roots as the full run. From the root
these commands run just the two suites and rebuild the graph certificates
independently, as in full verification.

```bash
set -euo pipefail
eval "$(python3 -B tools/verification/paths.py "$EVIDENCE")"
mkdir "$out"
export MODEL_JOBS=2 JAVA_TOOL_OPTIONS=-XX:ActiveProcessorCount=2
tlc=0 quint=0
python3 -B tools/verification/deadline.py 7200 python3 -Bu tools/verification/models.py "$out" || tlc=$?
if (( tlc == 0 )); then
  python3 -B tools/verification/deadline.py 3600 python3 -Bu -m tools.verification.quint.graphs "$out" "$out/tlc-graphs" --check || tlc=$?
fi
python3 -B tools/verification/deadline.py 3600 python3 -Bu -m tools.verification.quint.collect "$out" || quint=$?
python3 -B tools/verification/deadline.py 600 python3 -Bu -m tools.verification.quint.compare "$out" "$tlc" "$quint"
(( tlc == 0 && quint == 0 ))
```

For a discrepancy rehearsal in a disposable copy change the equality
between `s.claimed` and worker membership in Interaction's Coherent to
inequality. Run verify. Require a nonzero exit, a completed TLC stage,
the failing Quint result under check/none, all 210 raw results, an ordered
180-row comparison and no fast or runner log.

Linux uploads the entire evidence directory even after errors. Freeze the
workflow URL, head, tested SHA, artifact IDs and digests. Download both
artifacts and follow the [review brief](../../.agents/agents/reviewer.md).
In a clean checkout of the exact tested commit with a fresh local verify,
use the same cache and tool roots. Run the following with the two unpacked
verification directories and full SHAs.

```bash
eval "$(python3 -B tools/verification/paths.py '')"
python3 -B -m tools.verification.quint.audit DOWNLOAD LOCAL HEAD_SHA TESTED_SHA
```

The audit checks the retained replay inputs byte for byte, regenerates typed
IR with pinned Quint from the tested tree and checks both IR inventories
including compiler logs. It replays traces against the fresh IR, reruns the
complete control set, checks the receipts and compares every obligation's
outcome and coverage with the local run. Valid witness paths may differ.
Review the diff from the PR head to the tested tree separately. Hosted
acceptance stays pending until those artifacts are available and verified.

### Owner handoff

Keep #8 open and #13 blocked. Preserve the frozen oracle and dual evidence.
Two consecutive clean independent review rounds must cover the identical
equivalence revision and manifest. Retain both reports. Only Marek may
authorize a separate cutover revision outside this run. On that revision
make the independent backend the default, retire only TLC-specific setup,
CI and packaging inputs, update active guidance and repeat all four modes,
hosted verification, artifact download and two fresh independent rounds.
Changes restart the count. Obtain approval to merge and confirm the cutover
reached main before closing #8. To roll back the dual gate, revert the
implementation PR as a unit and run the original command on the pinned base.

## Executable correspondence

The [runner pool](../../tools/verification/runners.py) checks source hashes, case counts and
the [expected regression results](../../tools/verification/regressions.tsv) for each suite. Inspect `results.json`
and `RUNNER.log`. For each of the 71 mutants [the witness index](../../tools/verification/mutations.tsv) joins the runner name
and one-based trial number to the actual assertion and `RUNNER/NN.log`.
The generated `mutations.tsv` must match that index. Compilation must succeed before the specific runtime failure. Each baseline
must pass. [Trial recording](../../test/mutations/trial.py) preserves compiler commands and
observed diagnostics. A compile failure, wrong diagnostic or timeout fails.
The [case inventory](../../tools/verification/cases.tsv) pins each corpus,
including duplicate case identities, the assertions printed only in runner
logs and both table difference lines for each transition mutant. The
[checker](../../tools/verification/cases.py) sorts the projected identities
before hashing them. The original probes check ordered outcomes and effects.
The integration run includes all 117649 client and 15625 server six-event
traces. Inspect each mutation driver's `executions.jsonl` for control and
mutant exits, compiler proof, before and after source hashes and both streams.
A later compile failure invalidates the earlier proof.

The installed runner writes redirected traces directly to `installed/`
before checking status, row counts or agreement across runs. Both test and
verify run [failure controls](../../tools/verification/runner_controls.py). Inspect
`runner-controls/installed/readiness-1.jsonl` for the partial trace from
the deliberate exit 23 and `runner-controls/deadline.log` for the nested
timeout. See `controls.log` for the slow compiler and the closed and full
pipe checks. Inspect `runner-controls/cancel-SIGINT/`,
`runner-controls/cancel-SIGTERM/` and `runner-controls/cancel-SIGTERM-full/`
for the interrupted bootstrap logs and summaries. The full pipe stays open
and unread until the checks confirm exit 124 on timeout or 143 on driver-only
SIGTERM, retained stage evidence and removal of child processes and temporary
files.

| Family | Entry point | Required evidence |
| --- | --- | --- |
| suite | [source.sh](../../test/integration/source.sh) | Independent [Python peer](../../test/integration/wire/peer.py) in peer.jsonl, controlled.jsonl, regression.jsonl, edges.jsonl, metadata.jsonl and version probes |
| installed | [installed.sh](../../packaging/consumer/installed.sh) | Eleven conversations, negative imports, heap checks, handoff, reply and cleanup rows in installed.log and raw traces under installed/ |
| triage | [Triage](../../test/integration/triage/verify.sh) | 137 SQLite workflows, 33 negotiations, [case map](verification.md#triage-regression-scenarios), triage/results.jsonl and triage/traces |
| mutate | [table](../../test/mutations/mutate.py) | 13 runtime transitions |
| mutate-client | [client](../../test/mutations/mutate-client.py) | 8 correlations, deadlines, content and grant checks |
| mutate-wire | [wire](../../test/mutations/mutate-wire.py) | 3 notification and cancellation checks |
| mutate-cache-lifetime | [cache-lifetime](../../test/mutations/mutate-cache-lifetime.py) | 8 cache, refusal, cancellation and writer checks |
| mutate-payload-limits | [payload-limits](../../test/mutations/mutate-payload-limits.py) | 5 sizing, result, depth, priority and cursor checks |
| mutate-cleanup-catalogue | [cleanup-catalogue](../../test/mutations/mutate-cleanup-catalogue.py) | 5 cleanup, listing, metadata and content checks |
| mutate-terms-metadata | [terms-metadata](../../test/mutations/mutate-terms-metadata.py) | 4 terms, acknowledgement, clock and null checks |
| mutate-agreement-release | [agreement-release](../../test/mutations/mutate-agreement-release.py) | 4 agreement, identity, release and acknowledgement checks |
| mutate-generation-progress | [generation-progress](../../test/mutations/mutate-generation-progress.py) | 3 generation, tariff and progress checks |
| mutate-nested-cleanup | [nested-cleanup](../../test/mutations/mutate-nested-cleanup.py) | 1 nested cleanup check |
| mutate-work-retention | [work-retention](../../test/mutations/mutate-work-retention.py) | 4 retention and one-use checks |
| mutate-handoff-release | [handoff-release](../../test/mutations/mutate-handoff-release.py) | 3 release and promotion checks |
| mutate-approval-binding | [approval-binding](../../test/mutations/mutate-approval-binding.py) | 6 approval and preparation checks |
| mutate-cleanup | [cleanup](../../test/mutations/mutate-cleanup.py) | 4 release, stop, disposal and reply checks |

Use Triage's `after-review` for stale approval, `loss` for possible issue
without replay and `triage/receipts.jsonl` for exact receipt reconciliation.
Identity alone stays unresolved. The [red driver](../../packages/hekate-server/examples/red.py) distinguishes
a −32602 protocol error from an `isError` tool refusal. [CleanupBoundary](../../packaging/consumer/CleanupBoundary.hs)
and Triage's `controls.jsonl` keep an observed business result distinct from
subsequent cleanup failure.

## Package and test evidence

[Metadata regeneration](../../tools/verification/metadata.sh) deletes all five
generated Cabal files and the lock in a disposable copy. Compare Stack and
Cabal dependency closures with and without the test-only wire flag. See
`stack-plan.txt`, `stack-*wire-tests.json`, `verification-plan.json` and
`default-plan.json`. [Fast controls](../../tools/verification/controls.sh)
retain the discovery tripwire, boundary diff, neighbour input, seed,
replay and restored logs.

[Packaging](../../packaging/package.sh) creates one set of four archives.
Compare the names and hashes in `archives.sha256`, byte sizes and sorted
file hashes in `*.inventory.json` and the raw bytes in `pkg/`. The
[reader](../../packaging/archives.py) rejects unexpected prefixes, duplicate
members, missing files, extra files and changed bytes before extraction.
Each directory gets a standalone link check and `cabal check`. The
[projects](../../packaging/projects.py) have separate roots and registration
databases. For each of shared, client, server, triage and joint inspect
`*-inputs.json`, `*-roots.json` and `*-plan.json`. The full installed and
queue suites repeat the digest comparison on private extracts. The queue
application needs only shared and client. PairScope links both roles separately
with the extracted Queue and Supervisor modules.

The [API check](../../packaging/api.py) recompiles Buyer, Seller and
CleanupBoundary from the import, then compiles migrated copies with the
appropriate installed dependencies. Inspect `import.api`, `joint.api`,
`*.iface`, `api-settings.txt`, `api.diff` and `instances.diff`. The
[export map](../../packaging/api-map.tsv) records origin, visibility and
destination. The [support inventory](../../packaging/protocol.tsv) and
[type expectations](../../packaging/protocol.types) are separate.
Look for both red profiles in `quick-start.log`, purchase frames in
`purchase.log`, the pinned claim and receipt in `try.log` and the
independent Unicode reads in `stdio-DATE.jsonl`.

Use the [TLC entry point](formal/README.md#reproduce) for model work.
The full gate is `./tools/verify-release verify`. A populated results file
alone is insufficient. Verify the exact Git file set, source hashes,
revision, successful exit, final PASS marker, runner exits and all hash
checks before accepting the evidence.

## Triage regression scenarios

The [admission runner](../../test/integration/triage/admission.py) checks 154 wire cases on both dates and bindings. Invalid tool input returns a correlated refusal with its diagnostic. On July it also checks the completed result metadata and the stored offer before a corrected continuation. Protocol errors retain their own controls.

The 137 workflows run the [Triage caller](../../examples/triage/app/Main.hs) against an [instrumented peer](../../test/integration/triage/scenarios.py) on both protocol dates. Separate checks cover receipts, child processes, recovery and wire behavior. The runtime and both libraries build from recorded source distributions.

| Scenarios | Required evidence |
| --- | --- |
| `initial-field`, `initial-output`, `initial-title`, `initial-meta`, `initial-annotation` | Repeat the same unexpected declaration on both scans. Decline before the first prompt even with scripted approval. Check the differing path and the intended ticket, title, version, assignee and operation. No claim call, assignment or summary. |
| `approved-field`, `approved-annotation` | Allow the [approved variants](../../examples/triage/README.md). Show the accepted field description on each review. Require one committed assignment. |
| `assigned-one` | Return a matching assignment at revision 1 on both read paths. Require two unresolved domain failures, no prompts, no write calls and an unchanged store. |
| `restore-drift` | Lose the July HTTP continuation lookup, prompt again and change metadata on the restored scan. Expect `OfferChanged`, one initial call and no follow-up or write. |
| `different-initial`, `wrong-policy` | The declaration must be available before any write prompt. Triage checks the exact description and, when advertised, the private assignment scope. Reject unexpected terms locally even with scripted approval. No claim, assignment or summary entry. |
| `after-review`, `metadata`, `field`, `whitespace` | Change only the selected declaration after initial approval. Expect `OfferChanged`, no business receipt and no write. The raw comparison includes data omitted by the compact offer. |
| `duplicate`, `disappear`, `reorder` | Reject ambiguous or missing entries. Reordering object members must still allow the claim. |
| `drift`, `changed-pinned`, `pinned` | Recheck the July follow-up and required agreement. Refuse an unavailable agreement before asking. November retains its rejection of the private agreement. |
| `before`, `loss`, `interrupt` | Disconnect on opposite sides of commit or interrupt the worker after commit. Preserve uncertainty. Reopen SQLite through a new process. Verify an existing matching row, leave a missing one unresolved and never retry a claim during recovery. |
| `wrong`, `malformed`, `reuse-operation` | Validate domain identity and typed shape separately. No conflicting receipt can confirm a different claim. |
| `overlap`, `race`, `stale` | The shared supervisor admits each read once. Competing connections still need a service transaction. One same-version writer wins. A subsequent edit invalidates both stale intents. |
| `lookup-loss`, `stop-retry` | A restored HTTP lookup offers another decision in round one, giving review sequence 0, 1, 1. The operator can deny it. Terminate after loss of the stdio peer. |
| `natural-version`, `additional-fields` | Fail before prompting. Report the missing maximum at input `properties.expected.maximum` and the extra output property at `properties.team` with expected and received values. |
| `normal`, `decline`, `eof`, `stop-followup`, `expire` | Preserve lifecycle and pagination. Check cross-date reads, initial and follow-up refusals, empty input, and November HTTP re-initialization without business replay. |

The expected count is 31 November stdio, 32 November HTTP, 36 July stdio and 38 July HTTP cases. In a normal inspect-and-claim sequence with two pages the peer observes ten November messages or fourteen July messages. The count includes the preparation scan. The extra July prompt comes from the queue's state-only input requirement.

## Operator diagnostics

[Operator diagnostics](../../test/integration/triage/diagnostics.py) exercises missing keys in both positions, a reused operation, a ticket edited after inspection and an unknown multi-line refusal. Run all five on both dates and bindings, once with redirected stdout and once through a pseudo-terminal. The 20 comparisons cover 40 CLI invocations. Require identical details, a nonzero exit, no replay, no extra claim and no assignment by the client. Verify the complete row, including a quoted multi-line title. Unknown peer content must stay out of the report.

[Expiry](../../test/integration/triage/expiry.py) checks the failed key and the successful sibling for both dates. [Readiness retirement](../../test/integration/triage/retirement.py) checks the same ordered output after a single November repair and both reasons when neither read reaches the queue. It verifies that no second repair or automatic read occurs.

## Session retirement

[Retirement](../../test/integration/triage/retirement.py) exercises the actual queue and CLI. Fifteen competing handshakes leave the first pairing live. Sixteen evict it. Explicit deletion has the same effect on readiness. A valid expired notification gives an empty 404. One repair lets the sibling read run, while the combined command remains unresolved. A relay that changes only the 404 to 400 restores the original two failures. Padding on either DELETE field must preserve successful retirement, duplicate fields must leave the session live and 204 must omit Content-Length. [Lifetime](../../test/integration/triage/lifetime.py) uses fresh request IDs for repeated November lists.

## Paired reads and worker lifetime

[PairScope](../../test/integration/triage/PairScope.hs) drives the real supervisor and ticket reader through interrupted joins and a synchronous sibling failure. [Expiry](../../test/integration/triage/expiry.py) checks status preservation and independent paired reads through the packaged CLI. [Lifetime](../../test/integration/triage/lifetime.py) measures peer counts separately from local disposal, including abandoned initialization and eviction. [The runner](../../test/integration/triage/verify.sh) checks 12, 13 and 27 records respectively.

## HTTP response padding

[Padding](../../test/integration/triage/padding.py) checks six response variants including 4,352 spaces and tabs. The request size must remain 61,185 bytes with the same sequence of calls and no changes to the store. [July fields](../../test/integration/wire/shared/http_fields.py) sends 23 Triage requests covering method, tool, prompt and URI with exact correlation. The legitimate encoded controls still reach ordinary routing.

## Header fields and forwarded claims

- The [field-line checks](../../test/integration/wire/shared/fields.py) send 32 requests to Triage. Require 30 exact reads, including padded November session IDs. Names with an extra space or tab inside the encoded value remain mismatches. Keep all 50 repeated-field checks.
- The [relay](../../test/integration/triage/relay.py) varies only the final request. Test the original format, a trailing space and a trailing tab on each date. Require identical approvals, one committed version change, no remaining offer and a verified receipt on the opposite date. Recovery leaves the database unchanged.

## Repeated headers and terminal refusals

- [Repeated fields](../../test/integration/triage/repeated.py) checks all three required July headers on read, offer, assignment, prompt and resource requests. Every refusal preserves the stored row and all outstanding offers. An ordinary follow-up then spends the offer once.
- [Terminal refusals](../../test/integration/triage/refusals.py) changes only the title on each disallowed declaration, including a quoted name and embedded newline. Check the first terminal line and structured refusal, reject any prompt and observe only reads.

## Argument and storage bounds

- [Argument and import tests](../../test/integration/triage/limits.py) pass literal runtime delimiters as ticket keys, titles, worker names and operations. Verify ordered paired reads, exact approvals, unresolved mismatches and byte-identical stores after reads. Check both new and existing stores on import refusal.
- [Service tests](../../test/integration/wire/shared/edges.py) require a blocked call before valid November readiness and check the July mirrored header before method routing.
- [Joint boundary tests](../../test/integration/triage/lookup.py) combine both charged lookups and the compact assigned row at the limit. Compare one byte more in the title and four bytes more in the lookup charge.

## Mixed writers and metadata

[Mixed writers](../../test/integration/triage/lookup.py) use compact JSON against an unmodified peer and the installed client for recovery. Compare both keys just below or at the allowance with rejected keys above it. Exercise 12,000-character backspace and form-feed cases, tabs with identical compact lengths, short escaped keys, long ASCII, quotes, four-byte characters and U+2028. Inspect SQLite after each refusal, including offers created under the previous policy.

[Metadata tests](../../test/integration/wire/shared/metadata.py) run against both services. Exercise missing and malformed objects, progress token variants, opaque extensions and July logging levels. The [July request schema](https://modelcontextprotocol.io/specification/2026-07-28/schema#requestmetaobject) and [November token schema](https://modelcontextprotocol.io/specification/2025-11-25/schema#progresstoken) define the sender types. The rejection policy and exact errors are implementation choices.

## Request admission and recovery

[Direct requests](../../test/integration/triage/admission.py) cover 31 November cases and 32 July cases per binding. Both [November](https://modelcontextprotocol.io/specification/2025-11-25/basic#requests) and [July](https://modelcontextprotocol.io/specification/2026-07-28/basic#requests) require a string or integer ID. Check it before any session or business action. Keep zero and the empty string legal. The service uses signed 64-bit integer IDs. Mixed result and error fields in requests fail the same local envelope policy as the Haskell service.

The queue has no [November task support](https://modelcontextprotocol.io/specification/2025-11-25/basic/utilities/tasks#tool-level-negotiation). Reject task augmentation with −32601. Check the recognized [July capability objects](https://modelcontextprotocol.io/specification/2026-07-28/schema#clientcapabilities). Locally reject supplied `inputResponses` with −32602 because this service offers state-only continuations. [JSON Schema integers](https://json-schema.org/understanding-json-schema/reference/numeric#integer) include `1.0` and `10e-1`. Parse decimals exactly before converting bounded integral values. Cases include a fractional near-miss and the last usable successor.

[Recovery cases](../../test/integration/triage/roundtrip.py) compare the actual durable row with the saved intent after normal claims and after losing a committed reply. Read by full approval, identity and ticket on the original and opposite profiles and bindings. Test one byte beyond the limit, an escaped multibyte title at the limit, a revision changing from 9 to 10 and an imported zero byte. See [receipt limits](../../examples/triage/README.md#receipt-limits).

## Receipts and interrupted writes

- [24 receipt cases](../../test/integration/triage/receipt.py) compare the actual approved title and next revision after process restart. A controlled service repeats the same altered response on every path. Require a single stored assignment and count every business invocation.
- [42 controls](../../test/integration/triage/probe.py) cover pinned and ordinary writes, overlapping claims, early refusal, late drift and clean versus failed child joins. [Two forced terminations](../../test/integration/triage/restart.py) recover on the opposite date without a second write.
- [38 wire observations](../../test/integration/triage/wire.py) require silent notification handling over pipes and empty 202 over HTTP, a correlated invalid cursor error followed by a good listing, [November ping](https://modelcontextprotocol.io/specification/2025-11-25/basic/utilities/ping), July method removal, object-valued [extension settings](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning) and decoded [July name comparisons](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http#server-validation). The pagination recommendation is tested on [November](https://modelcontextprotocol.io/specification/2025-11-25/server/utilities/pagination) and [July](https://modelcontextprotocol.io/specification/2026-07-28/server/utilities/pagination).

## Dated negotiation

[33 additional requests](../../test/integration/triage/negotiation.py) run against child processes over pipes and loopback HTTP. They check IDs, success and error envelopes, status and exposed pairing headers. The harness also inspects a local peer’s session map after invalid initialization.

- The [November schema](https://modelcontextprotocol.io/specification/2025-11-25/schema#initializerequestparams) requires version, client identity and capabilities before pairing. The queue checks their types and the identity’s name and version.
- [July metadata](https://modelcontextprotocol.io/specification/2026-07-28/basic) requires version and capabilities. An omitted identity is valid. An invalid supplied identity is rejected. A matching unsupported version produces `-32022` with requested and supported values under [version negotiation](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning). [Streamable HTTP](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http) carries that failure as 400. A conflicting version header produces `-32020`.

The simple peer supports these local tool workflows. It uses no real accounts and does not model a remote peer changing its behavior without changing its declaration. Liveness, authenticated users, arbitrary schemas, streaming HTTP and production durability remain outside the experiment.
