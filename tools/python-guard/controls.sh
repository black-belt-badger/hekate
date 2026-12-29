#!/usr/bin/env bash
# Disposable Git history. Do not execute any of the fixture programs.
set -euo pipefail
guard=$1
git init -q "$2"
cd "$2"
commit() {
  git add -A
  git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm "$1"
  base=$(git rev-parse HEAD)
}
check() {
  "$guard" check "$PWD" "$base" --archive server "$PWD/ship.tar" > observed
}
reject() {
  local status=0
  check 2>diagnostic || status=$?
  if [[ $status != 1 ]] || ! grep -Fq "$1" diagnostic; then
    cat diagnostic >&2
    echo "Expected rejection containing $1, got exit $status" >&2
    exit 1
  fi
  echo "PASS rejected $1"
}
printf '%s\n' ship.tar observed diagnostic > .gitignore
echo 'The upstream Python SDK documents the protocol.' > README.md
tar -cf ship.tar README.md
mkdir tools
echo 'python3 --version' > tools/verify-release
touch peer.py
git add .
propose() {
  "$guard" inventory "$PWD" --archive server "$PWD/ship.tar" |
    sed '/"path":"peer.py"/s/"category":"Source","count":1,"exception":null/"category":"Peer","count":1,"exception":{"owner":"Hekate","reason":"Independent wire client","reproducer":"run peer test","reviewTrigger":"protocol change"}/' > .python-guard.jsonl
  git add .python-guard.jsonl
}
propose
grep -q '"category":"Peer"' .python-guard.jsonl
commit reviewed
check
echo 'A second Python SDK reference.' >> README.md
git add README.md
check
echo 'PASS reviewed peer and SDK prose'
sed -i s/Independent/Reclassified/ .python-guard.jsonl
git add .python-guard.jsonl
reject "not approved by target"
git restore --staged --worktree .python-guard.jsonl
touch .hidden.py
git add .hidden.py
reject '.hidden.py'
propose
reject 'not approved by target'
git restore --staged --worktree .python-guard.jsonl
git restore --staged --worktree .hidden.py
echo 'python3 --version' >> tools/verify-release
git add tools/verify-release
reject 'expected 1, found 2'
git restore --staged --worktree tools/verify-release
echo 'python3 -c "print(1)"' >> tools/verify-release
git add tools/verify-release
reject 'added (expected 0, found 1)'
git restore --staged --worktree tools/verify-release
echo '#!/usr/bin/env python3' > helper
tar -cf ship.tar README.md helper
reject 'helper'
rm helper
tar -cf ship.tar README.md
git rm -q peer.py
reject 'stale (expected 1, found 0)'
propose
check
commit reduced
touch peer.py
git add peer.py
propose
reject 'not approved by target'
echo 'PASS lowered target prevents restoration'
