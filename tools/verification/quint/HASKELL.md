# Haskell Quint pilot

Build the tools-only executable with Stack 3.11.1, GHC 9.10.3 and
LTS 24.67. The project pins the public `quint-tlc` Git dependency at
`1d19841e0f783c31adf74368a74773892423f50a`. From the repository root,
copy the build inputs into a private directory on an executable filesystem.
Use the normal shared Stack package store.

```bash
build=$(mktemp -d)
cp -R tools/verification/quint/{app,hekate-quint.cabal,package.yaml,stack.yaml,stack.yaml.lock} "$build/"
stack --stack-yaml "$build/stack.yaml" --system-ghc --no-install-ghc \
  --lock-file error-on-write build
candidate=$(stack --stack-yaml "$build/stack.yaml" --system-ghc --no-install-ghc \
  --lock-file error-on-write path --local-install-root)/bin/hekate-quint
```

Set `QUINT_TOOLS_DIR` to an external directory owned by this run. The public
`Verification.Quint.typecheckModel` API checks the cached Linux x86-64 Quint
0.35.1 standalone compiler with `sha256sum`. The first call uses `curl` to
download the compiler from the upstream release. Set `TMPDIR` to an external
writable directory. The warm executable needs the standalone asset and
`sha256sum` on PATH.

Run the compiler comparison from the repository root with an already installed
npm Quint 0.35.1 and a new evidence directory. Both compilers receive the same
source argument from the same directory. The comparison also checks a
deliberate type error and records the standalone cache contents.

```bash
tools/verification/quint/compare-typecheck.sh "$candidate" "$npm_quint" "$evidence/typecheck"
```

To check a configured case, typecheck its module into an evidence directory
and pass that directory and the original case inventory to the executable.
The command checks the configured state and edge counts and violation set.
For `intake/lost`, it also replays the generated `NoLateCancel` witness and
requires the July opaque cancellation after effect and before commitment.

```bash
mkdir "$evidence/ir"
"$candidate" typecheck docs/developer/formal/quint/Intake.qnt \
  "$evidence/ir/Intake.json" "$evidence/ir/Intake.log"
"$candidate" case "$evidence/ir" tools/verification/quint/cases.tsv \
  intake/lost "$evidence/intake-lost.json"
```

To explore the Intake model with custom obligations, create a JSON request in the evidence directory.
Supply only the model's declared constants and name the properties to check.

```json
{
  "constants": {"Fault": "none"},
  "invariants": ["Ordered", "SamePair", "CurrentWork"],
  "actions": ["Cancellation", "Final"]
}
```

```bash
"$candidate" explore docs/developer/formal/quint/Intake.qnt \
  "$evidence/request.json" "$evidence/graph.json" "$evidence/typecheck.log"
```

The report indexes the full states and labelled successor lists in the same
order. It contains initial indices, coverage and violation traces. A property
that takes a state and a successor set sees the whole set of distinct
successors. Action properties are tested on each labelled nonstuttering edge.
Reachability continues after a violation.

Use `explore-ir TYPED-JSON REQUEST REPORT` to reuse the original typed bytes
across repeated checks on the same module. For Interaction, the request can
include the configured `temporal` clause names and `withoutFairness: true`
for the paired stuttering control. The graph remains the same for both
outcomes. The report records the enabled targets of the entire fair action,
the two truth values for each progress clause at each state and the
unfair prefix with its stuttering suffix.

For independent replay, save the typed JSON and a witness array. Each step
contains its action label and projected state. Use the same `hidden` field
list in the exploration and replay requests when projection is needed.

```bash
"$candidate" typecheck docs/developer/formal/quint/Intake.qnt \
  "$evidence/Intake.json" "$evidence/diagnostics.log"
"$candidate" replay "$evidence/Intake.json" "$evidence/request.json" \
  intake/lost invariant NoLateCancel "$evidence/witness.json"
```

Use the `intake/lost` request with `NoLateCancel` in the invariant list to
generate that witness. The replay verifies the initial state, every labelled
step, the terminal predicate and the July cancellation scenario.
