# Contributing to Hekate

[Documentation and agent workflow](docs/agents.md)

Start with the [Haskell working agreement v1](.agents/workflow-v1.md),
[Hekate working agreement](.agents/HARNESS.md), [decisions](.agents/present.md)
and [independent review procedure](.agents/agents/reviewer.md). Link the numbered working branch through the issue’s Development panel and target `main`.

## Run the models

On x86-64 Linux, use Bash, Python 3.11+, curl, GNU coreutils, tar and xz.
From the repository root, install the pinned tools once with HTTPS access
to nodejs.org and registry.npmjs.org. No Haskell build or sudo is needed.

```bash
./tools/models install
```

Run the [models](docs/developer/formal/README.md) offline with

```bash
./tools/models
```

Expect `PASS 210 Quint cases, 3419 checks`. The command prints its results
directory. Open `FAMILY/CASE.json` there for the checks and traces. For a
failed run, see the diagnostic in the terminal and `../failure.json` when
available. Compiler logs are under `../ir/`.

## Linux setup

Use an x86-64 Linux clone with Git history and tag `import-v14.14`, a UTF-8
locale, writable executable user and temporary directories, outbound HTTPS
to public tool and package hosts and IPv4 loopback. On Ubuntu 24.04 install
the OS prerequisites below. Debian 13 also works. Include Bash, GNU coreutils,
findutils, diffutils, sed, grep, tar and gzip from the base system.

```bash
sudo apt-get update
sudo apt-get install -y build-essential ca-certificates curl git libffi-dev libgmp-dev libncurses-dev procps python3 python3-yaml python3-markdown xz-utils zlib1g-dev
sudo apt-get install -y cmark-gfm
```

From the repository root, the single clean verification command is
`./tools/verify-release verify`. No sibling checkout or pre-populated Haskell
store is needed. The identical command runs on Linux in CI. Each command
below includes bootstrap. Append a new external evidence path to choose its
location or use the printed temporary directory.

| Command from the root | Purpose |
| --- | --- |
| `./tools/verify-release bootstrap` | Check prerequisites, fetch missing tools, prepare both dependency stores and verify generated Cabal files and the Stack lock |
| `./tools/verify-release test` | Validate guidance, run Stack test, exercise discovery and replay in a disposable copy |
| `./tools/verify-release package` | Check archives, plans, installed API and isolated consumers |
| `./tools/verify-release verify` | Run all Quint cases before fast checks, packaging and every imported runner |

Use Python 3.11+ with SQLite, TOML and PyYAML and Python-Markdown. [Bootstrap](tools/verification/bootstrap.sh)
checks or installs Stack 3.11.1 (Hpack 0.39.6), GHC 9.10.3, and Cabal 3.16.1.0 using GHCup 0.2.6.2 as needed.
The model installer uses Node 24.22.3 and npm 11.19.1 or installs the verified
Linux x64 distribution. It installs Quint 0.35.1 from the [npm lock](tools/verification/quint/package-lock.json)
under the external cache with lifecycle scripts disabled. The backend uses
Python's standard library. Allow HTTPS to nodejs.org and registry.npmjs.org.
Keep each concurrent run's cache separate.
The Stack [lock](stack.yaml.lock) pins LTS 24.67. The Cabal projects use the
same public index state. The opt-in `wire-tests` flag prepares Warp and the
other peer dependencies for direct GHC runs. It adds nothing to the shipped
library. Each project build has its own registration database.

## Use prepared dependencies in a fresh shell

The cache defaults to `$XDG_CACHE_HOME/hekate` or `$HOME/.cache/hekate`.
Choose an absolute external `HEKATE_CACHE` to override it. The fallback tools
go under `$ZEROSHOT_TOOLS/bin` or `$HOME/.local/bin`, with separate GHCup
destinations. Select a writable executable external `TMPDIR` with room for
private snapshots, extracted projects and timed compilers. Use the same
settings for the shell and bootstrap. Symlink aliases into the checkout
are rejected. From the repository root in a fresh shell run

```bash
set -euo pipefail
settings=$(python3 -B tools/verification/paths.py '')
eval "$settings"
unset CABAL_CONFIG GHC_PACKAGE_PATH STACK_YAML MCP_DEMO_STORE
export GHC_ENVIRONMENT=-
stack test hekate-tests
```

This also prepares the shell for [Triage](examples/triage/README.md#try-it).
The [examples](examples/README.md) and [client guide](packages/hekate-client/README.md)
describe the independent caller and publisher projects. Keep build caches
outside archives. Normal Stack and Cabal working directories are ignored.

Add a new `*Spec.hs` exporting `spec` in [test/spec](test/spec). Regenerate
all five Cabal files with `stack build --test --dry-run` and review them and
the lock. Keep `-Wall -Werror`. Update [inventories](packaging/inventory)
for intentional distribution changes. Follow the [verification guide](docs/developer/verification.md)
for deadlines and evidence and the [review procedure](.agents/agents/reviewer.md)
for hosted acceptance. Only the owner decides merge or release.

## Check the Python inventory

After bootstrap, use the prepared shell above. Stage the intended tree and
run the [guard](tools/python-guard/check) against the full target commit.
Use a clean checkout for release evidence.

```bash
PYTHON_GUARD_BASE=$(git rev-parse origin/main) timeout 1500 ./tools/python-guard/check
```

Local runs default to HEAD. CI supplies the PR base or the previous main
commit. Both test and verify run the guard and record the result in
`python-guard.log`. The first run needs HTTPS access to GitHub for the
[tools-only Stack pin](tools/python-guard/stack.yaml). No sibling clone is used.
The [verification map](docs/developer/verification.md#python-inventory)
explains the staged policy, exceptions and removal procedure.

## Replay Triage against the independent queue

After bootstrap, use the prepared shell above. From the repository root, build
the external caller and replay against its separate Python peer. Use a fresh
external evidence directory and keep Python assertions enabled.

```bash
evidence=$(mktemp -d)
root=$PWD
cd examples/triage
cabal build --builddir="$evidence/build" exe:triage
triage=$(cabal list-bin --offline --builddir="$evidence/build" exe:triage)
export PYTHONPATH="$PWD"
unset PYTHONOPTIMIZE TRIAGE_PEER TRIAGE_CASE TRIAGE_TRACE TRIAGE_WORKER_MS
timeout 360 python3 -B "$root/test/integration/triage/exercise.py" \
  "$triage" "$evidence/traces" > "$evidence/workflows.jsonl"
timeout 45 python3 -B "$root/test/integration/triage/restart.py" \
  "$triage" > "$evidence/restart.jsonl"
cd "$root"
```

- In each protocol date and transport combination, the workflow replay
  exercises a normal claim of version 1 of `T-1` (`Sprawdź płatność – Łódź`)
  by Ada with operation `run-41`. It checks the committed successor at
  version 2 and reads it back through the other date and transport.
- In the `stale` control, Ada and Bea (`run-41` and `run-42`) review the
  same version 1. The fixture changes the title to `Revised` and the version
  to 2 before final approval. Both claims are refused, the queue records zero
  assignments, and the stored row stays at version 2 without an assignee.
- The restart replay claims `R-3` (`Verify Łódź timetable`) for Eva under
  `claim-56` with affirmative input. The peer holds the reply after committing
  and the harness kills the caller. A fresh stdio caller uses the other date
  and issues `check R-3 Eva claim-56 1 "Verify Łódź timetable"`. It verifies
  version 2 with clean shutdown, one commit and only `queue.receipt` after the
  loss. The harness runs both date directions.

The dates are `2025-11-25` and `2026-07-28`. The full `verify` command
also replays the packaged Triage runner with the extracted peer. Record the
source SHA, commands, results and downstream coverage in the PR evidence.
Use the [review brief](.agents/agents/reviewer.md) to reconstruct the change
from GitHub after landing. Record release availability and live-service
acceptance separately.

## Upgrading an existing checkout

Back up any local `.zeroshot/` plans, including `GH-1.md`, and `.hekate/`
cache or environment files to a new access-controlled directory outside the
checkout before retiring anything. Use `cp -a` on each existing directory
and compare names and contents with `diff -qr`. Check permissions and confirm
that the backup can be opened. Keep plans private. After verifying the
copies, manually retire only those obsolete directories if desired. The
verifier excludes them and never removes user state. Roll back by reverting
the single split PR and running the bootstrap documented at the restored
revision.
