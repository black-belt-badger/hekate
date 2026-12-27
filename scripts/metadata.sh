#!/usr/bin/env bash
# Force regeneration even if an edited Cabal file would make Hpack skip it.
set -euo pipefail
cp -R "$1" "$2"
(
  cd "$2"
  rm hekate.cabal triage/triage.cabal stack.yaml.lock
  stack --system-ghc --no-install-ghc build --test --dry-run
  stack --system-ghc --no-install-ghc ls dependencies > "$3/stack-plan.txt"
)
for file in hekate.cabal triage/triage.cabal stack.yaml.lock; do
  diff -u "$1/$file" "$2/$file"
done
grep -Fxq 'hekate 0.1.0.0' "$3/stack-plan.txt"
grep -Fxq 'triage 0.2.0.14' "$3/stack-plan.txt"
if grep -E '^(mcp-fourteen|mcp-client|mcp-server|mcp-protocol) ' "$3/stack-plan.txt"; then
  echo 'Unexpected MCP dependency in the Stack plan' >&2
  exit 1
fi
