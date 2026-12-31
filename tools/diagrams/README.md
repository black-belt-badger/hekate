# Hekate dependency diagrams

CI resolves two Linux Cabal plans from the checkout, with `wire-tests` off
and on. The repository views cover Shared, Client, Server, Triage and the
two configurations of the test suite. The diagram-specific wire plan selects
bundled zlib so its resolved units are independent of the system zlib version.
Each view records the selected unit,
direct edges, transitive reachability and unresolved component choices.

## Regenerate and check

Use Stack 3.11.1, Cabal 3.16.1.0, the GHC 9.10.3 Ubuntu 20.04 x86-64
bindist used by Linux CI, Java 21, Fontconfig and an initialized Cabal
index. The compiler ABI and unit identifiers are included in the views.
The separate Stack lock pins the Common tooling packages and leaves
Hekate's package builds independent of the diagram tools.

Use [the pinned asset preparation script](https://github.com/black-belt-badger/haskell-verification-tools/blob/7990d9a3ea0464bc1babc6b3d9556f4ab2f5b3f7/checks/diagram-svg/prepare.sh)
to populate an empty asset directory. Run these commands from the repository root.

```sh
./tools/diagrams/build --write "$assets"
./tools/diagrams/build --check "$assets"
./tools/diagrams/build --write "$assets" project
./tools/diagrams/build --check "$assets" project
```

The repository build owns `derived/repo/diagrams`. Refresh the project
catalog when adopting a new repository bundle. Pin the source revision,
the commit containing the generated bundle and the SHA-256 of that
commit's `derived/repo/diagrams/index.json`. Keep that commit reachable
from the project history. The project build reads it with `git archive`
and owns `derived/project/diagrams`.

The Linux push workflow checks both trees. Its successful default-branch
run provides the project bundle to the public Hekate Pages workflow.
The project catalog currently selects the three libraries and Triage
from Hekate itself. Module imports, execution sequences, C4 and separate
demo repository views are tracked in [Hekate #63](https://github.com/black-belt-badger/hekate/issues/63).
