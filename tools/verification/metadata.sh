#!/usr/bin/env bash
# Regenerate in a disposable tree so stale committed files cannot repair themselves.
set -euo pipefail
cp -R "$1" "$2"
cd "$2"
files=(packages/hekate-{client/hekate-client,shared/hekate-shared,server/hekate-server}.cabal
       test/hekate-tests.cabal examples/triage/triage.cabal stack.yaml.lock)
rm -- "${files[@]}"
stack=(stack --system-ghc --no-install-ghc)
"${stack[@]}" build --test --dry-run
for file in "${files[@]}"; do diff -u "$1/$file" "$file"; done
"${stack[@]}" ls dependencies --test > "$3/stack-plan.txt"
for flag in wire-tests -wire-tests; do
  "${stack[@]}" ls dependencies json --test --flag "hekate-tests:$flag" > "$3/stack-$flag.json"
done
cabal build --offline --enable-tests --only-dependencies --dry-run all
cp dist-newstyle/cache/plan.json "$3/default-plan.json"
python3 tools/verification/graphs.py "$3"
