#!/usr/bin/env bash
set -euo pipefail
out=$(realpath -m "${1:?output directory required}")
mkdir -p "$out"
jar=$(realpath "${TLA2TOOLS:?set TLA2TOOLS to v1.8.0}")
echo "9b36e67cd0e1200c7c9cb7cb33ee3b23ace9df55d15e90a9a939f04a5a771ea1  $jar" | sha256sum --quiet -c -
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp "$(dirname "$0")"/{Interaction.tla,Reviewed.tla,Reviewed.cfg} "$tmp/"
cd "$tmp"
for pair in none:OK width:OK deep:OK combined:OK freezeIssued:CanChangeIssued blind:Known schema:Compatible drift:BoundAtIssue early:JoinedOnReturn \
  assume:NoGuess wrongReceipt:Verified keepRetry:Cleared keepHandoff:Cleared \
  cached:NewSample guess:ReturnKnowledge silent:ReturnKnowledge weak:ReceiptResult missingFirst:MissingIsUnresolved \
  first:NoMissingFirst restored:NoRestoredChange before:NoLostBeforeFollow after:NoLostAfterFollow conflict:NoConflict identity:NoIdentity \
  retryChange:NoRetryChange handoffChange:NoHandoffChange lateChange:NoLateChange \
  yes:NoVerified missing:NoMissing changed:NoChangedSample follow:NoFollow; do
  kind=${pair%:*}; expected=${pair#*:}; fault=$kind; fp=0
  case "$kind" in first|restored|before|after|conflict|identity|yes|missing|changed|follow|retryChange|handoffChange|lateChange|deep|combined|width) fault=none;; esac
  sed "s/Fault = \"none\"/Fault = \"$fault\"/" Reviewed.cfg > case.cfg
  if [[ "$kind" == width ]]; then
    sed -i 's/Slots = 2/Slots = 3/' case.cfg
    fp=6
  elif [[ "$kind" == deep ]]; then
    sed -i 's/MaxRound = 1/MaxRound = 3/;s/MaxRetry = 1/MaxRetry = 2/;s/Slots = 2/Slots = 1/' case.cfg
    fp=4
  elif [[ "$kind" == combined ]]; then
    sed -i 's/MaxRound = 1/MaxRound = 2/;s/MaxRetry = 1/MaxRetry = 2/' case.cfg
    fp=11
  fi
  case "$kind" in lateChange) echo "PROPERTY $expected" >> case.cfg;;
    first|restored|before|after|conflict|identity|yes|missing|changed|follow|retryChange|handoffChange) echo "INVARIANT $expected" >> case.cfg;; esac
  cp case.cfg "$out/$kind.cfg"
  rc=0; log="$out/$kind.log"
  timeout 240 java -XX:+UseParallelGC -Xmx2g -cp "$jar" tlc2.TLC -workers 1 -fp "$fp" -cleanup -config case.cfg Reviewed.tla >"$log" 2>&1 || rc=$?
  if [[ "$expected" == OK ]]; then
    test "$rc" = 0
    grep -Fq 'No error has been found' "$log"
    grep -Fq 'Checking 5 branches of temporal properties for the complete state space' "$log"
    grep -F '0 states left on queue.' "$log" | tail -1
  elif [[ $kind == cached || $kind == guess || $kind == silent || $kind == lateChange ]]; then
    test "$rc" = 13
    grep -Fq "Action property $expected is violated" "$log"
  else
    test "$rc" = 12
    grep -Fq "Invariant $expected is violated" "$log"
  fi
  echo "PASS reviewed $kind $expected"
done
