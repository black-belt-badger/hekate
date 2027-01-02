# Hekate dependency diagrams

CI resolves two Linux Cabal plans from the checkout, with `wire-tests` off
and on. The repository views cover Shared, Client, Server, Triage and the
two configurations of the test suite. Both diagram plans select bundled zlib so the Triage HTTP client and wire
test unit identifiers are independent of the system zlib version.
Each view records the selected unit,
direct edges, transitive reachability and unresolved component choices.

## Regenerate and check

Use Stack 3.11.1, Cabal 3.16.1.0, the GHC 9.10.3 Ubuntu 20.04 x86-64
bindist used by Linux CI (ABI `b4c3`), Java 21, Fontconfig and an initialized Cabal
index. The compiler ABI and unit identifiers are included in the views.
The separate Stack lock pins the Common tooling packages and leaves
Hekate's package builds independent of the diagram tools.

Use [the pinned asset preparation guide](https://github.com/black-belt-badger/haskell-verification-tools/tree/c66a004a056490349e4ac9b5e7bfe61565626b23/checks/diagram-svg)
to populate an empty asset directory. Pass the successful Linux verify
artifact as `$evidence`. Run these commands from the repository root.

```sh
./tools/diagrams/build --write "$assets" repo "$evidence"
./tools/diagrams/build --check "$assets" repo "$evidence"
./tools/diagrams/build --write "$assets" project
./tools/diagrams/build --check "$assets" project
./tools/diagrams/build --write "$assets" c4
./tools/diagrams/build --check "$assets" c4
```

The repository build owns `derived/repo/diagrams`. Refresh the project
catalog when adopting a new repository bundle. Pin the source revision,
the commit containing the generated bundle and the SHA-256 of that
commit's `derived/repo/diagrams/index.json`. Keep that commit reachable
from the project history. The project build reads it with `git archive`
and owns `derived/project/diagrams`.

## Observed C4 scenarios

The two C4 runs use the first, serialized inspection from each of the
November and July Triage STDIO normal cases. The reducer checks peer ingress
against released client receipts and projects only method names and
correlation IDs. The passing verification fixture checks the CLI exit
status. Triage reports clean STDIO cleanup after joining the peer. The
diagram shows the controlled test peer. It leaves out the rest of the
claim, subsequent CLI invocations and the HTTP transport.

The C4 catalog pins the exact installed Triage plan, matching Client and
Shared views, and both observed runs. The repository tree records omissions
for library and TUI runtime, Compose system context, and explicit component
wiring. Hekate has no supported TUI run or verified requirement mappings for
these observations. Accordingly, neither appears as a published scenario or
requirement claim. Compiler module capture and additional runtime evidence
remain in [Hekate #63](https://github.com/black-belt-badger/hekate/issues/63).

After verification, Linux CI checks the repository and both project trees.
A successful default-branch push supplies the two checked bundles to the
public Hekate Pages workflow.
