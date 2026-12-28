#!/usr/bin/env bash
set -euo pipefail
out=$(realpath -m "$1")
mkdir -p "$out"
jar=$(realpath "${TLA2TOOLS:?set TLA2TOOLS to v1.8.0}")
echo "cb415ca1d408c5201e7c039921969700e7829451ebc53605b3e500b866e7b04d  $jar" | sha256sum --quiet -c -
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp "$(dirname "$0")"/Cleanup.{tla,cfg} "$tmp/"
cd "$tmp"
python3 -IB - "$jar" "$out" <<'PY'
from pathlib import Path
import re, subprocess, sys
jar, out = sys.argv[1], Path(sys.argv[2])
faults = dict(parent="Recorded", child="Recorded", forget="Quarantine", reuse="NoTraffic",
              stop="Delivered", dispose="Delivered", both="Exact")
witnesses = dict(repair="NoRepair", combined="NoCombined", july="NoJuly")
base = Path("Cleanup.cfg").read_text()
for name, expected in {"none":"OK", **faults, **witnesses}.items():
    cfg, log = out/(name+".cfg"), out/(name+".log")
    cfg.write_text(base+"INVARIANT "+expected+"\n" if name in witnesses
                   else base.replace('Fault = "none"',f'Fault = "{name}"'))
    with log.open("w") as fp:
        rc = subprocess.run(["java","-XX:+UseParallelGC","-Xmx512m","-cp",jar,"tlc2.TLC",
                             "-workers","1","-fp","7","-cleanup","-config",cfg,"Cleanup.tla"],
                            stdout=fp,stderr=subprocess.STDOUT,timeout=60).returncode
    trace = log.read_text()
    if name == "none":
        size = "1072 states generated, 1072 distinct states found, 0 states left on queue."
        assert rc == 0 and "No error has been found" in trace and size in trace, trace[-900:]
        print(size)
    else:
        assert rc == 12 and f"Error: Invariant {expected} is violated." in trace, (name,rc,trace[-900:])
        states = [dict(re.findall(r'^/\\ (\w+) = (.+)$',s,re.M))
                  for s in re.split(r'^State \d+:',trace,flags=re.M)[1:]]
        end = states[-1]
        phases = ['"child"'] if end["route"] == '"child404"' else []
        phases += ['"parent"','"decide"','"stop"','"dispose"','"publish"','"done"']
        assert [s["phase"] for s in states] == phases[:len(states)]
        if name in ("parent","child"):
            assert states[-2]["phase"] == f'"{name}"' and '"deferred"' in end["raw"]
            assert end["recorded"] == states[-2]["recorded"]
        elif name == "forget":
            assert end["phase"] == '"parent"' and end["recorded"] == '<<"failed">>' and end["quarantine"] == "FALSE"
        elif name == "reuse":
            assert end["phase"] == '"stop"' and end["quarantine"] == "TRUE" and '"probe"' in end["traffic"]
        else:
            assert end["phase"] == '"done"'
            if name in ("stop","dispose"):
                assert end[name] == '"deferred"' and end["ticket"] == "<<>>"
            elif name == "both":
                assert all(end[k] in ('"raised"','"deferred"') for k in ("stop","dispose"))
                assert '"StopFailed"' in end["ticket"]
            elif name == "combined":
                assert end["route"] == '"child404"' and end["raw"] == '<<"deferred", "lazyOK">>'
                assert end["stop"] == end["dispose"] == '"deferred"' and end["traffic"] == "<<>>"
                assert end["ticket"] == '<<TRUE, "BothFailed">>'
            else:
                assert end["ticket"] == '<<FALSE, "Clean">>'
                if name == "repair":
                    assert end["route"] == '"child404"' and end["traffic"] == '<<"recover", "probe">>'
                else:
                    assert end["route"] == '"jul"' and end["raw"] == '<<"lazyOK">>' and end["traffic"] == '<<"probe">>'
    print("PASS cleanup",name,expected)
PY
