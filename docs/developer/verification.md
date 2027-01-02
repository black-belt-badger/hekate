# Verification map

Run `./tools/verify-release verify` at the root after the [Linux prerequisites](../../CONTRIBUTING.md).
Use [the reviewer brief](../../.agents/agents/reviewer.md) for frozen inputs and hosted evidence.
The verifier snapshots tracked and new source files, checks their hashes,
and checks the tag commit. See `summary.txt`, `run.log` and `source.sha256`
in the printed external directory. The default worker counts are
`BUILD_JOBS=2 EXEC_JOBS=2`. Each may be 1. Models run before executable tests.
Each executable runner has one hour, with shorter per-probe limits in the scripts.
Bootstrap has 90 minutes, metadata checks 10 minutes, fast tests 20 minutes,
controls and package checks 30 minutes each and the executable pool 180 minutes.
The model suite has 60 minutes. Its wrapper allows one extra minute for startup
and cleanup. The 300-minute CI deadline covers the entire job and can expire
before an individual stage reaches its limit. Timeouts fail the run.

[The Linux deadline supervisor](../../tools/verification/deadline.py) gives each stage
and mutation trial a separate session and temporary directory.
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

[Run the models](../../CONTRIBUTING.md#run-the-models) independently or as
the first verification gate after setup. The [case table](../../tools/verification/quint/cases.tsv)
lists inputs, invariants, action and progress checks, expected violations
and reachable state and edge counts. An empty violations column means
every listed property must hold. A fault can violate several properties.

Inspect `models.log`, `quint/ir/` and `quint/results/` in the evidence directory.
The [finite backend](../../tools/verification/quint/explore.py) explores each
distinct configuration to completion and replays safety counterexamples.
Each typecheck has two minutes and the suite has one hour. See the
[model assumptions](formal/README.md) for scope and fairness.

To audit a saved verification directory, check out its exact revision and
[prepare the shell](../../CONTRIBUTING.md#use-prepared-dependencies-in-a-fresh-shell).
Run `python3 -B tools/verification/evidence.py DIRECTORY verify` from the root.
The audit typechecks the checkout's Quint sources in a temporary directory.
It replays the saved safety traces and fairness-control prefixes with each
case's parameters, checking initial states, labelled steps and endpoints.
Every saved `withoutFairness` control must report `violated` and show a
replayable stuttering counterexample. The saved compiler output is for inspection.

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

[installed.sh](../../packaging/consumer/installed.sh) stages a fresh workspace
from the package evidence and runs the Stack-built `hekate-installed` executable
there. The compiler probes use the exact Hekate library unit IDs from the
joint archive build plan. The runner reports named `CASE installed/…` entries
on stderr and retains the existing proof markers and trace filenames.
To replay against an existing package result, load the prepared environment
from [contributor setup](../../CONTRIBUTING.md) and run
`packaging/consumer/installed.sh /absolute/package-evidence/installed`
with a fresh `installed` directory name.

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
[reader](../../packaging/haskell/Archive.hs) rejects unexpected prefixes, duplicate
members, missing files, extra files and changed bytes before extraction.
The Hspec mode control extracts Triage with non-executable `run.sh` and executable
`app/TriagePeer.hs`, checks permissions and runs the script through Bash.
Each extracted directory gets `haddock-bundles check-markdown` from the pinned
packaging Stack project, followed by `cabal check`. The [documentation Hspec suite](../../packaging/haskell/DocumentationSpec.hs) checks
the source snapshot, guide routes, published examples and standalone package fixtures.
The test, package and verify modes record its results in `navigation.log`. The
[projects](../../packaging/haskell/Projects.hs) have separate roots and registration
databases. For each of shared, client, server, triage and joint inspect
`*-inputs.json`, `*-roots.json` and `*-plan.json`. The full installed and
queue suites repeat the digest comparison on private extracts. The queue
application needs only shared and client. PairScope links both roles separately
with the extracted Queue and Supervisor modules.

The [API check](../../packaging/haskell/api-map/Main.hs) recompiles Buyer, Seller and
CleanupBoundary from the import, then compiles migrated copies with the
appropriate installed dependencies. Inspect `import.api`, `joint.api`,
`*.iface`, `api-settings.txt`, `api.diff` and `instances.diff`. The
[export map](../../packaging/api-map.tsv) records origin, visibility and
destination. The [support inventory](../../packaging/protocol.tsv) and
[type expectations](../../packaging/protocol.types) are separate.
Look for both red profiles in `quick-start.log`, purchase frames in
`purchase.log`, the pinned claim and receipt in `try.log` and the
independent Unicode reads in `stdio-DATE.jsonl`.

Use the [model command](../../CONTRIBUTING.md#run-the-models) for model work.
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

[PairScope](../../test/integration/triage/PairScope.hs) drives the real supervisor and ticket reader through interrupted joins and a synchronous sibling failure. [Expiry](../../test/integration/triage/expiry.py) checks status preservation and independent paired reads through the packaged CLI. [Lifetime](../../test/integration/triage/lifetime.py) measures peer counts separately from local disposal, including abandoned initialization and eviction. [The runner](../../test/integration/triage/verify.sh) checks 12, 15 and 27 records respectively.

## HTTP response padding

[Padding](../../test/integration/triage/padding.py) checks six response variants including 4,352 spaces and tabs. The request size must remain 61,185 bytes with the same sequence of calls and no changes to the store. [July fields](../../test/integration/wire/shared/http_fields.py) sends 23 Triage requests covering method, tool, prompt and URI with exact correlation. The legitimate encoded controls still reach ordinary routing.

## Header fields and forwarded claims

- The [field-line checks](../../test/integration/wire/shared/fields.py) send 32 requests to Triage. Require 30 exact reads, including padded November session IDs. Names with an extra space or tab inside the encoded value remain mismatches. Keep all 50 repeated-field checks.
- The [relay](../../test/integration/triage/relay.py) varies only the final request. Test the original format, a trailing space and a trailing tab on each date. Require identical approvals, one committed version change, no remaining offer and a verified receipt on the opposite date. Recovery leaves the database unchanged.

## Repeated headers and terminal refusals

- [Repeated fields](../../test/integration/triage/repeated.py) checks all three required July headers on read, offer, assignment, prompt and resource requests. Every refusal preserves the stored row and all outstanding offers. An ordinary follow-up then spends the offer once. The same runner accepts a single Content-Length with trailing space or tab and rejects duplicate lengths, including padded duplicates.
- [Terminal refusals](../../test/integration/triage/refusals.py) changes only the title on each disallowed declaration, including a quoted name and embedded newline. Check the first terminal line and structured refusal, reject any prompt and observe only reads.

## Argument and storage bounds

- [Argument and import tests](../../test/integration/triage/limits.py) pass literal runtime delimiters as ticket keys, titles, worker names and operations. Verify ordered paired reads, exact approvals, unresolved mismatches and byte-identical stores after reads. Check both new and existing stores on import refusal.
- [Service tests](../../test/integration/wire/shared/edges.py) require a blocked call before valid November readiness and check the July mirrored header before method routing.
- [Joint boundary tests](../../test/integration/triage/lookup.py) combine both charged lookups and the compact assigned row at the limit. Compare one byte more in the title and four bytes more in the lookup charge.

## Mixed writers and metadata

[Mixed writers](../../test/integration/triage/lookup.py) use compact JSON against an unmodified peer and the installed client for recovery. Compare both keys just below or at the allowance with rejected keys above it. Exercise 12,000-character backspace and form-feed cases, tabs with identical compact lengths, short escaped keys, long ASCII, quotes, four-byte characters and U+2028. Inspect SQLite after each refusal, including offers created under the previous policy.

[Metadata tests](../../test/integration/wire/shared/metadata.py) run against both services. Exercise missing and malformed objects, progress token variants, opaque extensions and July logging levels. The [July request schema](https://modelcontextprotocol.io/specification/2026-07-28/schema#requestmetaobject) and [November token schema](https://modelcontextprotocol.io/specification/2025-11-25/schema#progresstoken) define the sender types. The rejection policy and exact errors are implementation choices.

## Request admission and recovery

[Direct requests](../../test/integration/triage/admission.py) cover 38 November cases and 39 July cases per binding. Both [November](https://modelcontextprotocol.io/specification/2025-11-25/basic#requests) and [July](https://modelcontextprotocol.io/specification/2026-07-28/basic#requests) require a string or integer ID. Check it before any session or business action. Keep zero and the empty string legal. The service uses signed 64-bit integer IDs. Mixed result and error fields in requests fail the same local envelope policy as the Haskell service.

The queue has no [November task support](https://modelcontextprotocol.io/specification/2025-11-25/basic/utilities/tasks#tool-level-negotiation). Reject task augmentation with −32601. Check the recognized [July capability objects](https://modelcontextprotocol.io/specification/2026-07-28/schema#clientcapabilities). Locally reject supplied `inputResponses` with −32602 because this service offers state-only continuations. [JSON Schema integers](https://json-schema.org/understanding-json-schema/reference/numeric#integer) include `1.0` and `10e-1`. Parse decimals exactly before converting bounded integral values. Cases include a fractional near-miss and the last usable successor.

[Recovery cases](../../test/integration/triage/roundtrip.py) compare the actual durable row with the saved intent after normal claims and after losing a committed reply. Read by full approval, identity and ticket on the original and opposite profiles and bindings. Test one byte beyond the limit, an escaped multibyte title at the limit, a revision changing from 9 to 10 and an imported zero byte. See [receipt limits](../../examples/triage/README.md#receipt-limits).

## Receipts and interrupted writes

- [24 receipt cases](../../test/integration/triage/receipt.py) compare the actual approved title and next revision after process restart. A controlled service repeats the same altered response on every path. Require a single stored assignment and count every business invocation.
- [42 controls](../../test/integration/triage/probe.py) cover pinned and ordinary writes, overlapping claims, early refusal, late drift and clean versus failed child joins. [Two forced terminations](../../test/integration/triage/restart.py) recover on the opposite date without a second write.
- [50 wire observations](../../test/integration/triage/wire.py) require silent notifications over pipes, empty HTTP 202 for a July notification with only version metadata, empty 400 on a method or version mismatch, a correlated invalid cursor error followed by a good listing, [November ping](https://modelcontextprotocol.io/specification/2025-11-25/basic/utilities/ping), July method removal, object-valued [extension settings](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning) and decoded [July name comparisons](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http#server-validation). The pagination recommendation is tested on [November](https://modelcontextprotocol.io/specification/2025-11-25/server/utilities/pagination) and [July](https://modelcontextprotocol.io/specification/2026-07-28/server/utilities/pagination).

## Dated negotiation

[33 additional requests](../../test/integration/triage/negotiation.py) run against child processes over pipes and loopback HTTP. They check IDs, success and error envelopes, status and exposed pairing headers. The harness also inspects a local peer’s session map after invalid initialization.

- The [November schema](https://modelcontextprotocol.io/specification/2025-11-25/schema#initializerequestparams) requires version, client identity and capabilities before pairing. The queue checks their types and the identity’s name and version.
- [July request metadata](https://modelcontextprotocol.io/specification/2026-07-28/basic) requires version and capabilities. An omitted identity is valid. An invalid supplied identity is rejected. A matching unsupported version produces `-32022` with requested and supported values under [version negotiation](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning). [Streamable HTTP](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http) carries that failure as 400. A conflicting version header produces `-32020`.

The simple peer supports these local tool workflows. It uses no real accounts and does not model a remote peer changing its behavior without changing its declaration. Liveness, authenticated users, arbitrary schemas, streaming HTTP and production durability remain outside the experiment.

## Python inventory

[Hekate #55](https://github.com/black-belt-badger/hekate/issues/55) adopts
[the shared guard](https://github.com/black-belt-badger/haskell-verification-tools/tree/c1c7c9ee3c836aaab9975f8d2d08b8297e173105/python-guard)
from [green push CI](https://github.com/black-belt-badger/haskell-verification-tools/actions/runs/52572991530).
The [policy](../../.python-guard.jsonl) records each location, normalized
invocation, phase, artifact and count. The [caller map](../../tools/python-guard/callers.tsv)
adds the inputs, outputs, failure, destination and owning Hekate area for every
tracked script. Review the map when changing a caller, script body, transport,
fixture, archive or package version. Its paths must match Git in index order.

### What runs

The baseline at [b45c749](https://github.com/black-belt-badger/hekate/tree/b45c749f5b9c18e4f03d74bfe86180056cdfd41f)
has 100 tracked Python files. Four are fixture-only (public, controlled_peer,
receipt_peer and scenarios). None is unused or historical. The legacy public
fixture still runs. No additional interpreter shebangs were found.

| Git surface | Command occurrences | Reachability |
| --- | ---: | --- |
| Setup | 3 | Linux prerequisite installation, bootstrap import/socket heredoc and Cabal store query |
| Verification | 85 | release driver 10, models 2, metadata 1, controls 1, source 34 (including the wire peer), Triage 36, local patch check 1 |
| Packaging | 13 | package 7 and installed consumers 6 |
| Installed | 3 | Triage stdio child, HTTP POST and session DELETE |

The first three rows total 101 occurrences across 97 command keys. The
guard reports 100 as Mandatory and one required wire launch as Peer.
The local patch entry repeats guidance outside CI. Sum the count field
to include all seven Triage heredocs.
Documentation and manifest entries are tracked separately. Commands in
the root/client quick start and the Triage Try it block also run during
packaging. The server guide, optional HTTP walkthrough, repair heredoc and
contributor replays describe manual entry points. The Triage add syntax
also appears as an inline example. Linux installs the interpreter, PyYAML
and Python-Markdown. The ten heredocs comprise bootstrap, one source check,
seven Triage checks and the manual repair.

All four release modes require [paths.py](../../tools/verification/paths.py)
after argument checks and before evidence allocation or stage selection.
[The driver](../../tools/verify-release) starts each stage under deadline.py,
records the interpreter version and finishes with evidence.py. Bootstrap
calls [models](../../tools/models) install, which resolves paths again.
Model execution nests the deadline supervisor and the Quint collector.
Test adds guidance, workflow, unit, path, navigation and runner controls.
Package builds four Cabal archives and runs the extracted guides. Verify
combines these paths with models and 17 runners. Dynamic calls include
the three installed probes selected in a loop, 14 mutation drivers selected
by name, nested deadlines, and subprocesses using the current interpreter.
Static counts measure source occurrences, including branches and repeated
heredocs. They cannot measure process counts, imports or changes inside
Python bodies. Repeat the trace on a clean revision with a PATH wrapper
that records only known script names and interpreter modes. Inspect the
stage logs and rerun with the interpreter absent.

On the baseline checkout, removing the interpreter from PATH stopped all
four modes at path selection (exit 2, no evidence directory) and both model
modes (exit 127). Packaging ran the Red driver once and the queue peer eight
times. In a separate extracted Triage project, reading one seeded ticket
over each binding on both dates produced the expected row and Clean. The
two HTTP reads used nine POST helpers and one session DELETE in total.
Without Python the four reads exited 1, with a missing stdio process or
HTTP TransportLost. Selecting a copy of the peer still used the interpreter.

[Baseline push CI](https://github.com/black-belt-badger/hekate/actions/runs/52558016223)
took 12m40s for test and 29m41s for verify. Both artifacts contain the source
manifest, summary, stage logs, plans, controls and upgrade evidence. Verify
also includes four archives under `pkg/`, model inputs, Quint results,
installed and Triage records, runner hashes and mutation witnesses.

### Shipped files and independent checks

The server archive ships the Red driver. The other three archives contain no
Python files. Triage starts its own executable for the SQLite queue peer,
loopback POST and session DELETE. Its installed integration check runs both
transports on both dates with an empty executable search path. Fault-injection
tests can select an executable stdio peer with `TRIAGE_PEER`.

Two independent **test peers** have reviewed exceptions. Red checks both
dates over stdio in the packaged quick start pending
[#52](https://github.com/black-belt-badger/hekate/issues/52). The wire peer
exercises the quote implementation without Hekate codecs in
[#58](https://github.com/black-belt-badger/hekate/issues/58). Each launch
and shipped copy has its own record. These remain required checks.
Count files by source phase and calls by command phase even for Peer rows.

### Enforcing a reduction

Run the [contributor command](../../CONTRIBUTING.md#check-the-python-inventory).
The 25-minute guard stage checks the Git index, including hidden files.
It builds Stack archives from an index copy. Test builds fresh Cabal archives
there too. Verify checks the actual Cabal archives in `pkg/`. Keep all eight
labels, including empty results. Stage all changes before comparing. The
release snapshot also includes unstaged and untracked source files.

Only the adoption parent above can initialize the reviewed policy blob.
All later targets must contain a policy. Protect the workflow, guard script,
pin and lock in review. For a retirement, first compare good and deliberately
failing evidence with the successor. Remove the caller, lower its rows and
update the map and guides together. Preserve exception metadata on surviving
keys. A newly generated inventory cannot raise a target allowance. The
[controls](../../tools/python-guard/controls.sh) exercise this with a disposable
history. Treat program arguments in static output as source material.
