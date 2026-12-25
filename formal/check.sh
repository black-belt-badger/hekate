#!/usr/bin/env bash
set -euo pipefail
out=$(realpath -m "${1:?output directory required}")
mkdir -p "$out"
jar=$(realpath "${TLA2TOOLS:?set TLA2TOOLS to the official v1.8.0 tla2tools.jar}")
echo "9b36e67cd0e1200c7c9cb7cb33ee3b23ace9df55d15e90a9a939f04a5a771ea1  $jar" | sha256sum --quiet -c -
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp "$(dirname "$0")"/Interaction.{tla,cfg} "$tmp/"
cd "$tmp"
for pair in none:OK wide:OK four:OK old:NoStale late:NoLate rotation:Pinned drop:Preserved \
  seal:ExitSealed settle:JoinedIdle lateHandoff:HandoffOpen rotatedHandoff:HandoffPinned \
  omitAge:Renewed omitPast:Advanced success:NoSuccess recovery:NoRecovery drain:NoDrain noIssue:NoSuccess; do
  kind=${pair%:*}; expected=${pair#*:}; fault=$kind; fp=0
  case "$kind" in
    success|recovery|drain|wide|four) fault=none;;
  esac
  sed "s/Fault = \"none\"/Fault = \"$fault\"/" Interaction.cfg >case.cfg
  case "$kind" in
    four) sed -i 's/Slots = 2/Slots = 4/' case.cfg; fp=2;;
    wide) sed -i 's/Slots = 2/Slots = 3/;s/MaxRetry = 2/MaxRetry = 4/' case.cfg; fp=1;;
    success|recovery|drain|noIssue) echo "INVARIANT $expected" >>case.cfg;;
  esac
  cp case.cfg "$out/$kind.cfg"
  rc=0
  log="$out/$kind.log"
  timeout 180 java -XX:+UseParallelGC -Xmx2g -cp "$jar" tlc2.TLC -workers 1 -fp "$fp" -cleanup -config case.cfg Interaction.tla >"$log" 2>&1 || rc=$?
  if [[ $expected == OK || $kind == noIssue ]]; then
    test "$rc" = 0
    grep -Fq 'No error has been found' "$log"
    grep -Fq 'Checking 4 branches of temporal properties for the complete state space' "$log"
    grep -F '0 states left on queue.' "$log" | tail -1
    if [[ $kind == noIssue ]]; then echo "PASS noIssue removes the success witness"; continue; fi
  else
    test "$rc" = 12
    grep -Fq "Invariant $expected is violated" "$log"
    if [[ $kind == success || $kind == recovery || $kind == drain ]]; then
      echo "PASS reached $kind"; continue
    fi
  fi
  echo "PASS $kind $expected"
done
