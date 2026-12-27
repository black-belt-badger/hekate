# Verification map

Run `./scripts/hekate verify` at the root after the [Linux prerequisites](CONTRIBUTING.md).
Use [the reviewer brief](REVIEWER.md) for frozen inputs and hosted evidence.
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

[The Linux deadline supervisor](scripts/deadline.py) gives each stage,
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

The local rehearsal used Debian 13 on x86-64 with 16 logical CPUs and
46 GiB RAM. With four concurrent families, running the original model suite
took 7 min 16 s. With two build workers and warm dependency stores, the
initial fast run took 85 s including the negative controls and the archive
run took 143 s. These are measurements of individual stages. Budget extra
time for a cold dependency build and the full executable corpus. Each
`summary.txt` records the tested revision, worker counts, wall time and CPU
time per stage. Keep it alongside `versions.txt` and the manifest.

## Model correspondence

The [model inputs](formal) match `import-v14.14` byte for byte. The ten
runner scripts differ from their imported versions only in the SHA-256
checksum they require for the TLC JAR.
[The outcome index](scripts/models.tsv) records all 180 tag outcomes with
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

[Shutdown](formal/history.sh) requires each ordering of stop and release,
both outcomes for each and both disposal outcomes, then publication of the
exact ticket. `shutdown.tsv` compares these 16 rows with the missing-schedules
control. Inspect `history/schedules/` and `history/schedules-control/`. Only
stop-first, release OK, stop failed can disappear, once per disposal outcome.
See [model limitations and manual correspondence](FORMAL.md).

## Executable correspondence

Each tag runner keeps its name and assertions. [The pool](scripts/runners.py)
checks the imported totals and source hashes per copy. Inspect `results.json`
and `RUNNER.log`. For each of the 71 mutants [the witness index](scripts/mutations.tsv) joins tag script
and one-based trial number to the actual assertion and `RUNNER/NN.log`.
The generated `mutations.tsv` must match that index. Compilation must succeed before the specific runtime failure. Each baseline
must pass. [Trial recording](checks/trial.py) preserves compiler commands and
observed diagnostics. A compile failure, wrong diagnostic or timeout fails.
The installed runner writes redirected traces directly to `installed/`
before checking status, row counts or agreement across runs. Both test and
verify run [failure controls](checks/runner_controls.py). Inspect
`runner-controls/installed/readiness-1.jsonl` for the partial trace from
the deliberate exit 23 and `runner-controls/deadline.log` for the nested
timeout. See `controls.log` for the slow compiler and the closed and full
pipe checks. Inspect `runner-controls/cancel-SIGINT/`,
`runner-controls/cancel-SIGTERM/` and `runner-controls/cancel-SIGTERM-full/`
for the interrupted bootstrap logs and summaries. The full pipe stays open
and unread until the checks confirm exit 124 on timeout or 143 on driver-only
SIGTERM, retained stage evidence and removal of child processes and temporary
files.

| Tag family | Candidate check | Required evidence |
| --- | --- | --- |
| suite | [check.sh](check.sh) | Independent [Python peer](checks/peer.py) in peer.jsonl, controlled.jsonl, regression.jsonl, edges.jsonl, metadata.jsonl and version probes |
| installed | [installed.sh](checks/installed.sh) | Eleven conversations, negative imports, heap checks, handoff, reply and cleanup rows in installed.log and raw traces under installed/ |
| triage | [Triage](triage/verify.sh) | 137 SQLite workflows, 33 negotiations, [case map](triage/FINDINGS.md), triage/results.jsonl and triage/traces |
| mutate | [table](checks/mutate.py) | 13 runtime transitions |
| mutate-client | [client](checks/mutate-client.py) | 8 correlations, deadlines, content and grant checks |
| mutate-wire | [wire](checks/mutate-wire.py) | 3 notification and cancellation checks |
| mutate-fifth | [fifth](checks/mutate-fifth.py) | 8 cache, refusal, cancellation and writer checks |
| mutate-sixth | [sixth](checks/mutate-sixth.py) | 5 sizing, result, depth, priority and cursor checks |
| mutate-seventh | [seventh](checks/mutate-seventh.py) | 5 cleanup, listing, metadata and content checks |
| mutate-eighth | [eighth](checks/mutate-eighth.py) | 4 terms, acknowledgement, clock and null checks |
| mutate-ninth | [ninth](checks/mutate-ninth.py) | 4 agreement, identity, release and acknowledgement checks |
| mutate-tenth | [tenth](checks/mutate-tenth.py) | 3 generation, tariff and progress checks |
| mutate-eleven | [eleven](checks/mutate-eleven.py) | 1 nested cleanup check |
| mutate-twelve | [twelve](checks/mutate-twelve.py) | 4 retention and one-use checks |
| mutate-thirteen | [thirteen](checks/mutate-thirteen.py) | 3 release and promotion checks |
| mutate-fourteen | [fourteen](checks/mutate-fourteen.py) | 6 approval and preparation checks |
| mutate-cleanup | [cleanup](checks/mutate-cleanup.py) | 4 release, stop, disposal and reply checks |

Use Triage's `after-review` for stale approval, `loss` for possible issue
without replay and `triage/receipts.jsonl` for exact receipt reconciliation.
Identity alone stays unresolved. The [red driver](examples/red.py) distinguishes
a −32602 protocol error from an `isError` tool refusal. [CleanupBoundary](checks/CleanupBoundary.hs)
and Triage's `controls.jsonl` keep an observed business result distinct from
subsequent cleanup failure.

## Package and test evidence

[Metadata regeneration](scripts/metadata.sh) deletes generated files in a
disposable copy and compares both Hpack files and the lock. Inspect
`stack-plan.txt`, `verification-plan.json` (Cabal with test dependencies) and
`consumer-plan.json` (Cabal with archived Triage). No extra Stack dependencies
or snapshot changes were needed. The two solvers select different Aeson
versions, 2.2.5.1 under LTS and 2.3.3.0 under the pinned Cabal index.
The installed comparison uses the latter on both sides. [The archive check](scripts/package.sh)
runs separate Cabal checks, checks both notices, builds Triage from the two
archives, and runs the literal README examples. See `archives.sha256`, `pkg/`,
`stdio-DATE.jsonl` and `quick-start.log`. The [installed comparison](scripts/api.py)
uses fresh project databases, the same dependency store, a fixed GHC and
identical print flags. See `api-settings.txt`, `normalization.txt`, both
`.api` files and `api.diff`. It includes interface export lists, qualified
browsing, instance details and recompilation of the tagged seller, buyer
and cleanup observer. [Fast controls](scripts/controls.sh) retain discovery,
the off-by-one diff, neighbour input, seed, replay and restored logs.

## Replacement and scope

The former mcp-fourteen Cabal file becomes [Hpack metadata](package.yaml)
and [generated hekate.cabal](hekate.cabal). The three MCP modules and their
internal namespace move to Hekate. Triage keeps its own package and gains a
license file. [verify.sh](verify.sh) delegates scheduling and evidence to
[the common command](scripts/hekate), [model gate](scripts/models.py) and
[runner pool](scripts/runners.py). No model, executable family or explanatory
history was retired. Strict warnings move out of distributed Cabal flags into
Stack and Cabal project settings. No protocol or runtime semantic change is
intended. Hosted checks, live client use and human review remain separate.
