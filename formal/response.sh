#!/usr/bin/env bash
set -euo pipefail
out=$(realpath -m "$1")
mkdir -p "$out"
jar=$(realpath "${TLA2TOOLS:?set TLA2TOOLS to v1.8.0}")
echo "9b36e67cd0e1200c7c9cb7cb33ee3b23ace9df55d15e90a9a939f04a5a771ea1  $jar" | sha256sum --quiet -c -
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp "$(dirname "$0")"/Response.{tla,cfg} "$tmp/"
cd "$tmp"
python3 -Bu - "$jar" "$out" <<'PY'
from pathlib import Path
import re, subprocess, sys
if not __debug__: raise SystemExit("enable assertions")
jar, out = sys.argv[1], Path(sys.argv[2])
faults = dict(lazy="Usable", overlap="OneAtATime", cross="Attributed", again="StopOnError",
              escape="Joined", forget="Verdict", ignoreBusy="Verdict", late="Closed",
              retouch="Stable", noSecond="Available", early="BeforeSettlement", lateMark="JoinFrozen")
witnesses = dict(two="NoTwo", busy="NoBusy", expiry="NoExpiry", join="NoJoin", missing="NoMissing")
base=Path("Response.cfg").read_text()
for name, expected in {"none":"OK", **faults, **witnesses}.items():
    cfg=out/(name+".cfg")
    cfg.write_text(base+"INVARIANT "+expected+"\n" if name in witnesses
                   else base.replace('Fault = "none"',f'Fault = "{name}"'))
    with (out/(name+".log")).open("w") as log:
        rc=subprocess.run(["java","-XX:+UseParallelGC","-Xmx512m","-cp",jar,"tlc2.TLC","-workers","1",
                           "-fp","7","-cleanup","-config",cfg,"Response.tla"],stdout=log,stderr=subprocess.STDOUT,timeout=60).returncode
    trace=(out/(name+".log")).read_text()
    if name=="none":
        size="170 states generated, 92 distinct states found, 0 states left on queue."
        assert rc==0 and "No error has been found" in trace and size in trace, trace[-700:]
        print(size)
    else:
        action=expected in ("Closed","Stable","JoinFrozen")
        assert rc==(13 if action else 12), (name,rc,trace[-500:])
        assert ("Action property " if action else "Invariant ")+expected+" is violated" in trace, (name,trace[-1200:])
    if name in witnesses or name in ("early","lateMark"):
        path=[dict(re.findall(r'^/\\ (\w+) = "?([^\s"]+)"?$',part,re.M)) for part in re.split(r'^State \d+:',trace,flags=re.M)[1:]]
        end=path[-1]
        assert path[0]["phase"]=="issued" and path[0]["attempts"]=="0"
        assert end["phase"]==("joining" if name in ("join","early","lateMark") else "done")
        if name in ("early","lateMark"):
            prior=path[-2]
            assert end["date"]=="nov" and end["input"]=="head" and end["active"]==end["attempts"]=="1"
            if name=="early":
                assert len(path)==4 and prior["phase"]=="reading"
                assert prior["released"]=="0" and end["released"]=="1"
            else:
                assert len(path)==5 and prior["phase"]=="joining" and prior["active"]=="1"
                assert prior["busy"]=="FALSE" and end["busy"]=="TRUE" and end["released"]=="0"
        elif name=="missing":
            assert end["date"]=="jul" and end["input"]=="deferred" and end["result"]=="transport" and end["released"]=="0"
        else:
            assert end["date"]=="nov" and end["input"]=="head"
            if name in ("two","join"):
                assert end["attempts"]=="2" and any(s["active"]=="1" for s in path)
                assert any(s["active"]=="2" for s in path)
                if name=="two": assert end["result"]=="ok" and end["released"]=="1"
                else: assert end["active"]=="2" and end["released"]=="0"
            else:
                assert any(s["active"]=="1" and s["busy"]=="TRUE" for s in path)
                assert end["attempts"]=="1" and end["result"]==("busy" if name=="busy" else "expired")
    print("PASS response",name,expected)
PY
