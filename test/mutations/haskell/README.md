# Haskell generation-progress mutation pilot

This opt-in Linux runner covers the unchanged-source control and the three
[numbered generation-progress rows](../../../tools/verification/mutations.tsv)
from the [Python family](../mutate-generation-progress.py). It runs
`bash test/integration/source.sh --generation-progress-only` for every case.
Each case uses a private copy of the detector inputs, and a mutation requires
exactly one matching source fragment. The full 71-mutant baseline remains
the cutover target after [#58](https://github.com/black-belt-badger/hekate/issues/58)
and [#59](https://github.com/black-belt-badger/hekate/issues/59).

## Build and compare

Use the [contributor prerequisites](../../../CONTRIBUTING.md#linux-setup)
and a prepared Cabal store. Linux must support `pidfd_open`.
Set `TMPDIR` to an existing external scratch directory and choose an
existing `evidence` directory outside the checkout and scratch. From the
root of a clean checkout:

```bash
root=$PWD
build=$(mktemp -d)
cp -R "$root/test/mutations/haskell/." "$build/"
(
  cd "$build"
  stack --system-ghc --no-install-ghc --lock-file error-on-write test
)
bin=$(cd "$build" && stack --system-ghc --no-install-ghc \
  --lock-file error-on-write path --local-install-root)
"$bin/bin/hekate-mutation-trial" "$root" "$evidence/haskell"
```

The pilot first builds the unchanged `hekate-projects` helper from its
committed Stack project and lock in private scratch. This setup has a separate
600-second deadline and records its command, stdout, stderr and status in
`haskell/setup`. A setup failure stops the pilot before the control runs.
In each fresh case tree, `packaging/haskell/projects` links directly to the
built `hekate-projects` executable at its private setup path. The existing
detector uses the same invocation and passes its original arguments and
Cabal input directly to that executable.

The control must pass before any edit runs. Cases
`01` to `03` require exit 1 and the exact expected stderr line after
compilation. Each case saves `stdout`, `stderr`, `detector.stderr`, the
`compiled` receipt, the compiler status and `result.json`.

For parity, run the existing Python family with assertions enabled from
a disposable copy of the same checkout. Create an external directory,
export `HEKATE_WITNESSES` with that directory, and unset `PYTHONOPTIMIZE`.
From the copy, use Python 3 with bytecode writes disabled to run
`test/mutations/mutate-generation-progress.py`. Save its stdout in the
file named by `python_log`. The comparison
reads the saved results with `jq` and checks the before and after source
hashes for both runners.

```bash
bash test/mutations/haskell/compare.bash "$root" "$evidence/haskell" \
  "$HEKATE_WITNESSES" "$python_log"
```

The pilot observes the existing script through Bash's `BASH_ENV`. Its
`ghc` function records the compiler status and its `timeout` function marks
where the detector starts on the stderr stream. The marker is removed from
the saved stderr. The detector's timeout runs in foreground mode so the
upstream process owner can stop the entire trial group. Synthetic tests
exercise outcome classification and private tree and process cleanup on
completion, timeout and interruption.
