#!/usr/bin/env bash
set -euo pipefail
out=$(realpath -m "$1")
mkdir -p "$out"
jar=$(realpath "${TLA2TOOLS:?set TLA2TOOLS to v1.8.0}")
echo "9b36e67cd0e1200c7c9cb7cb33ee3b23ace9df55d15e90a9a939f04a5a771ea1  $jar" | sha256sum --quiet -c -
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp "$(dirname "$0")"/Owner.{tla,cfg} "$tmp/"
cp "$(dirname "$0")"/Delivery.tla "$tmp/"
cd "$tmp"
for pair in none:OK noCaller:EnterScope noReader:EnterScope escape:NoEscape overwrite:FirstKept swallow:Rethrown stall:CanFinish stranded:CanReleaseO noSend:CanDeliverO omitFailure:CanReleaseO noJoin:CanJoinO during:NoInterruptedRelease double:NoRepeated failed:NoFailed clean:NoOrdinary; do
  name=${pair%:*}; expected=${pair#*:}
  cfg="$out/$name.cfg"; log="$out/$name.log"
  case "$expected" in
    NoEscape) sed "s/Fault = \"none\"/Fault = \"$name\"/" Owner.cfg > "$cfg";;
    No*) cp Owner.cfg "$cfg"; echo "INVARIANT $expected" >> "$cfg";;
    *) sed "s/Fault = \"none\"/Fault = \"$name\"/" Owner.cfg > "$cfg";;
  esac
  rc=0
  timeout 60 java -XX:+UseParallelGC -Xmx512m -cp "$jar" tlc2.TLC -workers 1 -fp 7 -cleanup -config "$cfg" Owner.tla >"$log" 2>&1 || rc=$?
  case "$expected" in
    OK) test "$rc" = 0; grep -Fq 'No error has been found' "$log"; grep -F '1176 states generated, 904 distinct states found, 0 states left on queue.' "$log" | tail -1;;
    *) test "$rc" = 12; grep -Fq "Invariant $expected is violated" "$log";;
  esac
  echo "PASS owner $name $expected"
done
# A failed entry check must reach the serving owner after actual delivery.
python3 -IB - "$out" <<'PY'
from pathlib import Path
import re, sys
def states(name):
    trace = (Path(sys.argv[1]) / (name + ".log")).read_text()
    return [dict(re.findall(r'^/\\ (\w+) = "?([^\s"]+)"?$', s, re.M))
            for s in re.split(r'^State \d+:', trace, flags=re.M)[1:]]
for name in ("noCaller", "noReader"):
    path = states(name)
    assert [s["signal"] for s in path] == ["idle","queued","sent"]
    assert all(s["scope"] == "serving" for s in path)
    assert (path[-1]["notices"],path[-1]["resource"]) == ("1","unwinding")
for name in ("during","double","failed","clean"):
    path = states(name)
    end = path[-1]
    assert end["scope"] == "outside" and end["count"] == "1"
    assert path[-2]["joined"] == "TRUE" and end["pending"] == end["propagated"]
    assert any(s["resource"] == "unwinding" for s in path)
    if name == "during":
        assert any(a["resource"] == "unwinding" and a["hits"] != b["hits"]
                   for a,b in zip(path,path[1:]))
        assert end["propagated"] == "first"
    elif name == "double":
        assert end["hits"] == "2" and end["propagated"] == "original"
    elif name == "failed":
        assert end["reported"] == "TRUE" and end["resource"] == "failed"
    else:
        assert end["hits"] == "0" and end["propagated"] == "-"
PY
