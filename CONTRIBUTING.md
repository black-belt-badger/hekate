# Contributing to Hekate

[Documentation and agent workflow](docs/agents.md)

Start with the [working agreement](AGREEMENT.md), [decisions](DECISIONS.md)
and [independent review procedure](REVIEWER.md). For issue #1 use the native
GitHub Development link to `issue-1-stack-foundation` and target `main`.

## Linux setup

Use an x86-64 Linux clone with Git history and tag `import-v14.14`, a UTF-8
locale, writable executable user and temporary directories, outbound HTTPS
to public tool and package hosts and IPv4 loopback. On Ubuntu 24.04 install
the OS prerequisites below. Debian 13 also works. Include Bash, GNU coreutils,
findutils, diffutils, sed, grep, tar and gzip from the base system.

```bash
sudo apt-get update
sudo apt-get install -y build-essential ca-certificates curl git libffi-dev libgmp-dev libncurses-dev patch procps python3 python3-yaml python3-markdown xz-utils zlib1g-dev
```

From the repository root, the single clean verification command is
`./scripts/hekate verify`. No sibling checkout or pre-populated Haskell
store is needed. The identical command runs on Linux in CI. Each command
below includes bootstrap. Append a new external evidence path to choose its
location or use the printed temporary directory.

| Command from the root | Purpose |
| --- | --- |
| `./scripts/hekate bootstrap` | Check prerequisites, fetch missing tools, prepare both dependency stores |
| `./scripts/hekate test` | Validate guidance, run Stack test, exercise discovery and replay in a disposable copy |
| `./scripts/hekate package` | Check archives, plans, installed API and both external consumers |
| `./scripts/hekate verify` | Require all model outcomes, then run fast checks, packaging and every imported runner |

Use Python 3.11+ with SQLite, TOML and PyYAML and Python-Markdown. [Bootstrap](scripts/bootstrap.sh)
checks or installs Stack 3.11.1 (Hpack 0.39.6), GHC 9.10.3, Cabal 3.16.1.0
and Java 21.0.13.1. Fallback downloads use GHCup 0.2.6.2 and Temurin.
TLC v1.8.0 is verified against the [verified upstream artifact digest](scripts/tools/README.md).
The Stack [lock](stack.yaml.lock) pins LTS 24.67. Both Cabal projects use the
same public index state. The opt-in `wire-tests` flag prepares Warp and the
other peer dependencies for direct GHC runs. It adds nothing to the shipped
library. Each project build has its own registration database.

For quick iterations after bootstrap, run `source .hekate/env` then
`stack test`. Use a new `*Spec.hs` in [test](test) exporting `spec`. Stack
regenerates both Cabal files. Check the diff before committing. The project
commands use isolated caches under `.hekate` by default. Override with an
absolute `HEKATE_CACHE`. Bootstrap installs missing tools under the user's
local bin directory. GHCup gets a separate destination for each tool,
including `hekate-cabal` and `hekate-stack`. Both are on the path in
`.hekate/env`. Set `TMPDIR` to an external executable filesystem with enough
space for disposable copies. See [verification](VERIFICATION.md) for worker
counts, deadlines, measurements and evidence locations.
