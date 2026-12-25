#!/usr/bin/env bash
set -euo pipefail
out=$(realpath -m "$1")
mkdir -p "$out"
jar=$(realpath "${TLA2TOOLS:?set TLA2TOOLS to v1.8.0}")
echo "9b36e67cd0e1200c7c9cb7cb33ee3b23ace9df55d15e90a9a939f04a5a771ea1  $jar" | sha256sum --quiet -c -
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp "$(dirname "$0")"/Intake.{tla,cfg} "$tmp/"
cd "$tmp"
for pair in none:OK late:Ordered rebind:SamePair token:Cancellation subscription:Cancellation undo:Final omit:NoticeEnabled strand:CanFinish noJuly:CanFinish \
  early:NoEarlyRefusal replaced:NoReplacement lost:NoLateCancel success:NoSuccess july:NoJulyCommit; do
  name=${pair%:*}; expected=${pair#*:}
  cfg="$out/$name.cfg"; log="$out/$name.log"
  case "$expected" in
    NoEarlyRefusal|NoReplacement|NoLateCancel|NoSuccess|NoJulyCommit) cp Intake.cfg "$cfg"; echo "INVARIANT $expected" >> "$cfg";;
    *) sed "s/Fault = \"none\"/Fault = \"$name\"/" Intake.cfg > "$cfg";;
  esac
  # Preserve the old reachability counterexamples when more than one
  # property detects the same injected mistake before its original step.
  case "$name" in
    late) sed -i 's/ ColdDenied//;s/PROPERTIES FreshOnly /PROPERTIES /' "$cfg";;
    rebind) sed -i 's/ StaleDenied//;s/PROPERTIES FreshOnly /PROPERTIES /' "$cfg";;
  esac
  rc=0
  timeout 60 java -XX:+UseParallelGC -Xmx512m -cp "$jar" tlc2.TLC -workers 1 -fp 7 -cleanup -config "$cfg" Intake.tla >"$log" 2>&1 || rc=$?
  case "$expected" in
    OK) test "$rc" = 0; grep -Fq 'No error has been found' "$log"; grep -F '0 states left on queue.' "$log" | tail -1;;
    Cancellation|Final) test "$rc" = 13; grep -Fq "Action property $expected is violated" "$log";;
    *) test "$rc" = 12; grep -Fq "Invariant $expected is violated" "$log";;
  esac
  echo "PASS intake $name $expected"
done
