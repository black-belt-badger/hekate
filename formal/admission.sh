#!/usr/bin/env bash
set -euo pipefail
out=$(realpath -m "${1:?output directory required}")
mkdir -p "$out"
jar=$(realpath "${TLA2TOOLS:?set TLA2TOOLS to v1.8.0}")
echo "9b36e67cd0e1200c7c9cb7cb33ee3b23ace9df55d15e90a9a939f04a5a771ea1  $jar" | sha256sum --quiet -c -
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp "$(dirname "$0")"/{Interaction.tla,Reviewed.tla,Admission.tla,Admission.cfg} "$tmp/"
cd "$tmp"
for pair in none:OK import:ImportSafe offer:OfferSafe ticket:CommitSafe operation:CommitSafe legacy:CommitSafe \
  pair:MetadataSafe open:MetadataSafe final:MetadataSafe spend:RejectionSafe \
  row:RowSafe level:ProfileSafe initial:InitialSafe ready:ReadySafe dispatch:RequestExact skipReady:ReadyViaNext bypass:NoBypass lossOnly:BothReturns replyOnly:BothReturns \
  joint:NoJointEdge first:NoInitialEdge recover:NoReadyRecovery \
  july:NoRetryJuly nov:NoRetryNovember tabs:NoTabPair edge:NoBoundary old:NoLegacyRefusal; do
  name=${pair%:*}; expected=${pair#*:}
  cfg="$out/$name.cfg"; log="$out/$name.log"
  case "$expected" in
    # Spending a malformed follow-up violates both properties. Check preservation first here.
    RejectionSafe) sed -e "s/Fault = \"none\"/Fault = \"$name\"/" -e "s/MetadataSafe RejectionSafe/RejectionSafe MetadataSafe/" Admission.cfg > "$cfg";;
    NoBypass) sed "s/Fault = \"none\"/Fault = \"$name\"/" Admission.cfg > "$cfg";;
    No*) cp Admission.cfg "$cfg"; echo "INVARIANT $expected" >> "$cfg";;
    *) sed "s/Fault = \"none\"/Fault = \"$name\"/" Admission.cfg > "$cfg";;
  esac
  # Preserve the specific original diagnostics where the new exact check
  # would otherwise also reject the injected transition in its source state.
  case "$name" in
    offer|ticket|operation|legacy|pair|open|final|row|level) sed -i '/^INVARIANT RequestExact$/d' "$cfg";;
  esac
  rc=0
  timeout 120 java -XX:+UseParallelGC -Xmx1g -cp "$jar" tlc2.TLC -workers 1 -fp 7 -cleanup -config "$cfg" Admission.tla >"$log" 2>&1 || rc=$?
  case "$expected" in
    OK) test "$rc" = 0; grep -Fq 'No error has been found' "$log"; grep -F '0 states left on queue.' "$log" | tail -1;;
    MetadataSafe|RejectionSafe|NoBypass) test "$rc" = 13; grep -Fq "Action property $expected is violated" "$log";;
    *) test "$rc" = 12; grep -Fq "Invariant $expected is violated" "$log";;
  esac
  echo "PASS admission $name $expected"
done
