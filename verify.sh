#!/usr/bin/env bash
# Run only from a named, immutable input snapshot. Each runner has its own build tree.
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
unset PYTHONOPTIMIZE
out=$(realpath -m "${1:?supply a new output directory outside this experiment}")
cd "$(dirname "$0")"
case "$out/" in "$PWD/"*) echo "choose an external directory" >&2; exit 2;; esac
mkdir -- "$out"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
inputs=(API.md LICENSE README.md REVIEW.md RUNTIME.md cabal.project check.sh checks examples mcp-fourteen.cabal formal FORMAL.md ACCEPTANCE.md src verify.sh triage)
manifest() {
  find "${inputs[@]}" -type f ! -path '*/__pycache__/*' ! -path '*/dist-newstyle/*' -print0 | LC_ALL=C sort -z | xargs -0 sha256sum
}
manifest > "$out/source.sha256"
tar --exclude=dist-newstyle --exclude=__pycache__ -cf - "${inputs[@]}" | tar -xf - -C "$tmp"
(
  cd "$tmp"
  sha256sum -c "$out/source.sha256" > "$out/snapshot.log"
)
# Independent model runs use separate working directories. All ten must
# finish successfully before any executable runner can start.
(cd "$tmp"; bash formal/check.sh "$out/formal") >"$out/model.log" & base=$!
(cd "$tmp"; bash formal/reviewed.sh "$out/extended") >"$out/reviewed-model.log" & reviewed=$!
(cd "$tmp"; bash formal/admission.sh "$out/admission") >"$out/admission-model.log" & admission=$!
(cd "$tmp"; bash formal/intake.sh "$out/intake") >"$out/intake-model.log" & intake=$!
(cd "$tmp"; bash formal/delivery.sh "$out/delivery") >"$out/delivery-model.log" & delivery=$!
(cd "$tmp"; bash formal/owner.sh "$out/owner") >"$out/owner-model.log" & owner=$!
(cd "$tmp"; bash formal/receipt.sh "$out/receipt") >"$out/receipt-model.log" & receipt=$!
(cd "$tmp"; bash formal/response.sh "$out/response") >"$out/response-model.log" & response=$!
(cd "$tmp"; bash formal/cleanup.sh "$out/cleanup") >"$out/cleanup-model.log" & cleanup=$!
(cd "$tmp"; bash formal/history.sh "$out/history") >"$out/history-model.log" & history=$!
failed=0
for pid in "$base" "$reviewed" "$admission" "$intake" "$delivery" "$owner" "$receipt" "$response" "$cleanup" "$history"; do wait "$pid" || failed=1; done
cat "$out"/{model,reviewed-model,admission-model,intake-model,delivery-model,owner-model,receipt-model,response-model,cleanup-model,history-model}.log
test "$failed" = 0
test "$(cat "$out"/{model,*-model}.log | grep -c '^PASS ')" = 180
python3 - "$tmp" "$out" <<'PY'
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess, sys, json, shutil, tempfile
base, out = map(Path, sys.argv[1:])
trials={"mutate":13, "mutate-client":8, "mutate-wire":3, "mutate-fifth":8, "mutate-sixth":5, "mutate-seventh":5, "mutate-eighth":4, "mutate-ninth":4, "mutate-tenth":3, "mutate-eleven":1, "mutate-twelve":4, "mutate-thirteen":3, "mutate-fourteen":6, "mutate-cleanup":4}
commands={"suite":["bash","check.sh",str(out)], "installed":["bash","checks/installed.sh"], "triage":["bash","triage/verify.sh",str(out/"triage")]}
commands.update({k:["python3","checks/"+k+".py"] for k in trials})
def run(name):
    with open(out/(name+".log"),"w") as log:
        with tempfile.TemporaryDirectory() as work:
            checkout=shutil.copytree(base,Path(work)/"source")
            rc=subprocess.run(commands[name],cwd=checkout,stdout=log,stderr=subprocess.STDOUT).returncode
            with open(out/(name+".hashes"),"w") as proof:
                hashes=subprocess.run(["sha256sum","-c",str(out/"source.sha256")],cwd=checkout,stdout=proof).returncode
    lines=(out/(name+".log")).read_text().splitlines()
    result=dict(runner=name,exit=rc,hashCheck=hashes,passed=sum(s.startswith("PASS ") for s in lines),
                detected=sum(s.startswith("DETECTED ") for s in lines),expected=trials.get(name,0))
    if name in ("suite","installed","triage"):
        result["patch1411"]=len({s for s in lines if s.startswith("PASS v14.11 ")})
        if result["patch1411"]!={"suite":0,"installed":1,"triage":1}[name]: result["exit"]=1
        if name=="installed":
            if "PASS v14.11 CleanupBoundary 70" not in lines or "PASS v14.10 ReplyScope 23" not in lines:
                result["exit"]=1
            if len({s for s in lines if s.startswith("CleanupBoundary ")})!=70: result["exit"]=1
            if "ReplyScope (JoinLate,Complete,[1],[1,0],[77],Clean)" not in lines: result["exit"]=1
        result["patch1410"]=len({s for s in lines if s.startswith("PASS v14.10 ")})
        if result["patch1410"]!={"suite":2,"installed":2,"triage":1}[name]: result["exit"]=1
        result["patch149"]=len({s for s in lines if s.startswith("PASS v14.9 ")})
        if result["patch149"]!={"suite":0,"installed":1,"triage":3}[name]: result["exit"]=1
        result["patch148"]=len({s for s in lines if s.startswith("PASS v14.8 ")})
        if result["patch148"]!={"suite":1,"installed":3,"triage":2}[name]: result["exit"]=1
        result["patch147"]=len({s for s in lines if s.startswith("PASS v14.7 ")})
        if result["patch147"]!=(2 if name=="triage" else 1): result["exit"]=1
        result["patch146"]=len({s for s in lines if s.startswith("PASS v14.6 ")})
        if result["patch146"]!=2: result["exit"]=1
    if name in ("suite","installed"):
        if sum(s.startswith("PASS v14 ") for s in lines)!=7: result["exit"]=1
        patch=[s for s in lines if s.startswith("PASS v14.1 ")]
        result["patch"]=len(patch)
        if len(patch)!=16 or len(set(patch))!=16: result["exit"]=1
        handoffs=[s for s in lines if s.startswith("PASS handoff ")]
        result["handoffs"]=len(handoffs)
        if len(handoffs)!=28 or len(set(handoffs))!=28: result["exit"]=1
    if name in ("installed","triage"):
        result["corrections"]=len({s for s in lines if s.startswith("PASS v14.2 ")})
        result["patch143"]=len({s for s in lines if s.startswith("PASS v14.3 ")})
        if result["corrections"]!=4 or result["patch143"]!=2: result["exit"]=1
    if name=="triage":
        result["patch144"]=len({s for s in lines if s.startswith("PASS v14.4 ")})
        if result["patch144"]!=2: result["exit"]=1
        result["patch145"]=len({s for s in lines if s.startswith("PASS v14.5 ")})
        if result["patch145"]!=3: result["exit"]=1
    if name=="installed":
        for tag,n in (("offer",32),("child",16)):
            for opt in (0,1):
                if sum(s.startswith(f"{tag}-{opt} ") for s in lines)!=n: result["exit"]=1
    if name=="triage" and rc==0:
        for probe,size in (("http-fields",23),("padding",7),("expiry",13),("lifetime",27),("retirement",16),("diagnostics",20)):
            if len((out/"triage"/(probe+".jsonl")).read_text().splitlines())!=size: result["exit"]=1
        result["workflows"]=len((out/"triage/results.jsonl").read_text().splitlines())
        result["negotiations"]=len((out/"triage/negotiation.jsonl").read_text().splitlines())
        if (result["workflows"], result["negotiations"])!=(137,33): result["exit"]=1
    if name in ("suite","triage") and rc==0:
        folder=out if name=="suite" else out/"triage"
        edges=[json.loads(line) for line in (folder/"edges.jsonl").open()]
        if len(edges)!=46 or len({(r["date"],r["via"],r["case"]) for r in edges})!=46:
            result["exit"]=1
        if sum(r.get("recovered",False) for r in edges)!=14 or sum(r.get("code")==-32020 for r in edges)!=18:
            result["exit"]=1
        records=[json.loads(line) for line in (folder/"metadata.jsonl").open()]
        if len(records)!=56 or len({(r["date"],r["via"],r["case"]) for r in records})!=56:
            result["exit"]=1
        if sum(r["rejected"] for r in records)!=30 or any(r["committed"]!=(name=="triage") for r in records):
            result["exit"]=1
    if name in ("suite","installed","triage"):
        expected_markers = {
            "suite": {"PASS v14.12 HTTP versions"},
            "installed": {"PASS v14.12 Decisions","PASS v14.12 Overlap"},
            "triage": {"PASS v14.12 argument and expiry checks","PASS v14.12 Triage HTTP versions"}
        }
        if {s for s in lines if s.startswith("PASS v14.12 ")} != expected_markers[name]:
            result["exit"] = 1
    if name in trials:
        result["assertions"]=[line[9:] for line in lines if line.startswith("DETECTED ")]
    if name=="suite":
        result["scenarios"]={p.name:len([json.loads(line) for line in p.open()]) for p in sorted(out.glob("*.jsonl"))}
        required={"methods.jsonl":8,"http-fields.jsonl":62,"fields.jsonl":37,"twelve.jsonl":107,"thirteen.jsonl":126,"roots.jsonl":44,"metadata.jsonl":56,"reverse.jsonl":48,"edges.jsonl":46}
        if any(result["scenarios"].get(k)!=n for k,n in required.items()):
            result["exit"]=1
        else:
            with (out/"thirteen.jsonl").open() as records:
                rejected=Counter(reason for row in map(json.loads,records) for reason in row.get("detected",[]))
            result["rejectedObservations"]=dict(rejected)
            if rejected!={"missing result or error":4,"mixed result and error":4,"wrong amount":4,
                         "wrong status":2,"wrong terminal cause":4,"missing terminal cause":4}:
                result["exit"]=1
    if name=="installed" and sum(line.startswith('{"mode":') for line in lines)!=11: result["exit"]=1
    print(json.dumps(result),flush=True)
    return result
with ThreadPoolExecutor(max_workers=5) as pool:
    results=list(pool.map(run,commands))
(out/"results.json").write_text(json.dumps(results,indent=2)+"\n")
if any(r["exit"] or r["hashCheck"] or r["detected"]!=r["expected"] for r in results):
    sys.exit("verification failed, see individual logs")
PY
manifest | cmp - "$out/source.sha256"
echo "Verified original source, snapshot, all ten models, suite, installed consumer, Triage and all mutation counts."
