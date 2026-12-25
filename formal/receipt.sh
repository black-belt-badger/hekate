#!/usr/bin/env bash
set -euo pipefail
out=$(realpath -m "$1")
mkdir -p "$out"
jar=$(realpath "${TLA2TOOLS:?set TLA2TOOLS to v1.8.0}")
echo "9b36e67cd0e1200c7c9cb7cb33ee3b23ace9df55d15e90a9a939f04a5a771ea1  $jar" | sha256sum --quiet -c -
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp "$(dirname "$0")"/Receipt.{tla,cfg} "$tmp/"
cd "$tmp"
for pair in none:OK firstWrong:FirstRecord rewrite:KeepFirst rewriteLast:KeepRead omitMedia:AllReads lazy:Provenance twice:Owner batch:ReleaseOrder asOK:ExactIssue fields:NoFieldRepair repair:NoRepair clock:NoClock july:NoJuly; do
  name=${pair%:*}; expected=${pair#*:}
  cfg="$out/$name.cfg"; log="$out/$name.log"
  case "$expected" in
    No*) cp Receipt.cfg "$cfg"; echo "INVARIANT $expected" >> "$cfg";;
    *) sed "s/Fault = \"none\"/Fault = \"$name\"/" Receipt.cfg > "$cfg";;
  esac
  rc=0
  timeout 60 java -XX:+UseParallelGC -Xmx512m -cp "$jar" tlc2.TLC -workers 1 -fp 7 -cleanup -config "$cfg" Receipt.tla >"$log" 2>&1 || rc=$?
  case "$expected" in
    OK) test "$rc" = 0; grep -Fq 'No error has been found' "$log"; grep -F '170 states generated, 170 distinct states found, 0 states left on queue.' "$log" | tail -1;;
    KeepFirst|KeepRead) test "$rc" = 13; grep -Fq "Action property $expected is violated" "$log";;
    *) test "$rc" = 12; grep -Fq "Invariant $expected is violated" "$log";;
  esac
  echo "PASS receipt $name $expected"
done
# Inspect the reads themselves, independently of the final witness label.
python3 -IB - "$out" <<'PY'
from pathlib import Path
import re, sys
def states(name):
    trace = (Path(sys.argv[1]) / (name + ".log")).read_text()
    return [dict(re.findall(r'^/\\ (\w+) = "?([^\s"]+)"?$', s, re.M))
            for s in re.split(r'^State \d+:', trace, flags=re.M)[1:]]
bad = states("firstWrong")
assert len(bad) == 2 and bad[1]["delivery"] == "field" and bad[1]["first"] == "ok"
swap = states("rewrite")
assert len(swap) == 5 and swap[4]["delivery"] == "short"
assert swap[1]["delivery"] == swap[3]["first"] != swap[4]["first"]
late = states("rewriteLast")
assert [s["step"] for s in late] == ["invoke","release","repair","ready","retire","done"]
assert late[4]["first"] == late[5]["first"] == late[1]["delivery"]
assert {(s["delivery"],s["issue"]) for s in late[-2:]} == {("ok","ok"), ("media","wrongMedia")}
for name, first, last in (("fields","field","short"), ("repair","deferred","interrupt"),
                          ("clock",None,"clock"), ("july","deferred",None)):
    path = states(name)
    expect = ["invoke","release","repair","ready","retire","done"] if last else ["invoke","release","done"]
    assert [s["step"] for s in path] == expect
    assert all(s["date"] == ("nov" if last else "jul") and s["status"] == "404" for s in path)
    actual = path[1]["delivery"]
    assert first is None or actual == first
    assert all(s["first"] == actual for s in path[1:])
    if last:
        assert path[4]["delivery"] == last and path[5]["issue"] == last
        assert [s["releases"] for s in path] == ["0","0","1","1","1","2"]
    else:
        assert path[2]["repairs"] == "0" and path[2]["releases"] == "1"
PY
