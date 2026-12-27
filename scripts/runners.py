"""Imported executable gates, each on a private copy of the snapshot."""
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os, subprocess, sys, json, shutil, tempfile
base, out = map(Path, sys.argv[1:])
trials={"mutate":13, "mutate-client":8, "mutate-wire":3, "mutate-fifth":8, "mutate-sixth":5, "mutate-seventh":5, "mutate-eighth":4, "mutate-ninth":4, "mutate-tenth":3, "mutate-eleven":1, "mutate-twelve":4, "mutate-thirteen":3, "mutate-fourteen":6, "mutate-cleanup":4}
commands={"suite":["bash","-x","check.sh",str(out)], "installed":["bash","-x","checks/installed.sh",str(out/"installed")], "triage":["bash","-x","triage/verify.sh",str(out/"triage")]}
commands.update({k:["python3","checks/"+k+".py"] for k in trials})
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
            command = [sys.executable, "scripts/deadline.py", "3600", *commands[name]]
            rc=subprocess.run(command,cwd=checkout,stdout=log,stderr=subprocess.STDOUT,
                              env=env).returncode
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
        if len(list((out/name).glob("*.log"))) != trials[name]:
            result["exit"] = 1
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
with ThreadPoolExecutor(max_workers=int(os.environ["EXEC_JOBS"])) as pool:
    results=list(pool.map(run,commands))
(out/"results.json").write_text(json.dumps(results,indent=2)+"\n")
with (out/"mutations.tsv").open("w") as table:
    for result in results:
        for index, assertion in enumerate(result.get("assertions", []), 1):
            name = result["runner"]
            print(f"checks/{name}.py", index, assertion, f"{name}/{index:02}.log", sep="\t", file=table)
if any(r["exit"] or r["hashCheck"] or r["detected"]!=r["expected"] for r in results):
    sys.exit("verification failed, see individual logs")
if (out/"mutations.tsv").read_bytes() != (base/"scripts/mutations.tsv").read_bytes():
    sys.exit("mutation witnesses changed, compare mutations.tsv with scripts/mutations.tsv")
