"""Executable regression checks, each on a private copy of the snapshot."""
from collections import Counter
from cases import check_cases
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os, subprocess, sys, json, shutil, tempfile
base, out = map(Path, sys.argv[1:])
trials={"mutate":13, "mutate-client":8, "mutate-wire":3, "mutate-cache-lifetime":8, "mutate-payload-limits":5, "mutate-cleanup-catalogue":5, "mutate-terms-metadata":4, "mutate-agreement-release":4, "mutate-generation-progress":3, "mutate-nested-cleanup":1, "mutate-work-retention":4, "mutate-handoff-release":3, "mutate-approval-binding":6, "mutate-cleanup":4}
commands={"suite":["bash","-x","test/integration/source.sh",str(out)], "installed":["bash","-x","packaging/consumer/installed.sh",str(out/"installed")], "triage":["bash","-x","test/integration/triage/verify.sh",str(out/"triage")]}
commands.update({k:["python3","test/mutations/"+k+".py"] for k in trials})
expected_results = {name: Counter() for name in ("suite", "installed", "triage")}
for row in (base / "tools/verification/regressions.tsv").read_text().splitlines():
    suite, marker = row.split("\t")
    expected_results[suite][marker] += 1

def run(name):
    with open(out/(name+".log"),"w") as log:
        with tempfile.TemporaryDirectory() as work:
            checkout=shutil.copytree(base,Path(work)/"source")
            env = os.environ.copy()
            if name in trials:
                witnesses = out / name
                witnesses.mkdir()
                env["HEKATE_WITNESSES"] = str(witnesses)
            print("Running", commands[name], flush=True)
            command = [sys.executable, "tools/verification/deadline.py", "3600", *commands[name]]
            rc=subprocess.run(command,cwd=checkout,stdout=log,stderr=subprocess.STDOUT,
                              env=env).returncode
            with open(out/(name+".hashes"),"w") as proof:
                hashes=subprocess.run(["sha256sum","-c",str(out/"source.sha256")],cwd=checkout,stdout=proof).returncode
    lines=(out/(name+".log")).read_text().splitlines()
    result=dict(runner=name,exit=rc,hashCheck=hashes,passed=sum(s.startswith("PASS ") for s in lines),
                detected=sum(s.startswith("DETECTED ") for s in lines),expected=trials.get(name,0))
    if name in expected_results:
        observed = Counter(line for line in lines if line.startswith(
            ("PASS regression ", "PASS supervisor-stop ", "PASS supervisor-review ")))
        if observed != expected_results[name]:
            result["exit"] = 1
            result["missingMarkers"] = list((expected_results[name] - observed).elements())
            result["unexpectedMarkers"] = list((observed - expected_results[name]).elements())
    if name == "installed":
        if len({s for s in lines if s.startswith("CleanupBoundary ")}) != 70:
            result["exit"] = 1
        if "ReplyScope (JoinLate,Complete,[1],[1,0],[77],Clean)" not in lines:
            result["exit"] = 1
    if name in ("suite","installed"):
        handoffs=[s for s in lines if s.startswith("PASS handoff ")]
        result["handoffs"]=len(handoffs)
        if len(handoffs)!=28 or len(set(handoffs))!=28: result["exit"]=1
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
    if name in trials:
        result["assertions"]=[line[9:] for line in lines if line.startswith("DETECTED ")]
        if len(list((out/name).glob("*.log"))) != trials[name]:
            result["exit"] = 1
    if name=="suite" and rc==0:
        result["scenarios"]={p.name:len([json.loads(line) for line in p.open()]) for p in sorted(out.glob("*.jsonl"))}
        required={"methods.jsonl":8,"http-fields.jsonl":62,"fields.jsonl":37,"work_retention.jsonl":107,"owner_handoff.jsonl":126,"roots.jsonl":44,"metadata.jsonl":56,"reverse.jsonl":48,"edges.jsonl":46}
        if any(result["scenarios"].get(k)!=n for k,n in required.items()):
            result["exit"]=1
        else:
            with (out/"owner_handoff.jsonl").open() as records:
                rejected=Counter(reason for row in map(json.loads,records) for reason in row.get("detected",[]))
            result["rejectedObservations"]=dict(rejected)
            if rejected!={"missing result or error":4,"mixed result and error":4,"wrong amount":4,
                         "wrong status":2,"wrong terminal cause":4,"missing terminal cause":4}:
                result["exit"]=1
    if name=="installed" and sum(line.startswith('{"mode":') for line in lines)!=11: result["exit"]=1
    if rc:
        result["exit"] = rc
    print(json.dumps(result),flush=True)
    return result
def checked_run(name):
    try:
        return run(name)
    except (OSError, ValueError, KeyError, TypeError) as error:
        return dict(runner=name, exit=1, hashCheck=1, detected=0, expected=trials.get(name, 0),
                    error=str(error))

with ThreadPoolExecutor(max_workers=int(os.environ["EXEC_JOBS"])) as pool:
    results=list(pool.map(checked_run,commands))
(out/"results.json").write_text(json.dumps(results,indent=2)+"\n")
with (out/"mutations.tsv").open("w") as table:
    for result in results:
        for index, assertion in enumerate(result.get("assertions", []), 1):
            name = result["runner"]
            print(f"test/mutations/{name}.py", index, assertion, f"{name}/{index:02}.log", sep="\t", file=table)
if any(r["exit"] or r["hashCheck"] or r["detected"]!=r["expected"] for r in results):
    sys.exit("verification failed, see individual logs")
if (out/"mutations.tsv").read_bytes() != (base/"tools/verification/mutations.tsv").read_bytes():
    sys.exit("mutation witnesses changed, compare mutations.tsv with tools/verification/mutations.tsv")
check_cases(out)
