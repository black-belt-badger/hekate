#!/usr/bin/env bash
set -euo pipefail
out=$(realpath -m "$1")
mkdir -p "$out"
jar=$(realpath "${TLA2TOOLS:?set TLA2TOOLS to v1.8.0}")
echo "cb415ca1d408c5201e7c039921969700e7829451ebc53605b3e500b866e7b04d  $jar" | sha256sum --quiet -c -
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp "$(dirname "$0")"/Delivery.{tla,cfg} "$tmp/"
cd "$tmp"
for pair in none:OK againCancel:Once againClose:Once drop:Owned orphan:Owned stuck:Forward early:Settled hide:Reported retract:Stable \
  repeat:NoRepeat shutdown:NoShutdown transfer:NoTransfer failure:NoError commit:NoCommit; do
  name=${pair%:*}; expected=${pair#*:}
  cfg="$out/$name.cfg"; log="$out/$name.log"
  case "$expected" in
    No*) cp Delivery.cfg "$cfg"; echo "INVARIANT $expected" >> "$cfg";;
    *) sed "s/Fault = \"none\"/Fault = \"$name\"/" Delivery.cfg > "$cfg";;
  esac
  rc=0
  timeout 60 java -XX:+UseParallelGC -Xmx512m -cp "$jar" tlc2.TLC -workers 1 -fp 7 -cleanup -config "$cfg" Delivery.tla >"$log" 2>&1 || rc=$?
  case "$expected" in
    OK) test "$rc" = 0; grep -Fq 'No error has been found' "$log"; grep -F '0 states left on queue.' "$log" | tail -1;;
    Stable) test "$rc" = 13; grep -Fq "Action property $expected is violated" "$log";;
    *) test "$rc" = 12; grep -Fq "Invariant $expected is violated" "$log";;
  esac
  echo "PASS delivery $name $expected"
done
