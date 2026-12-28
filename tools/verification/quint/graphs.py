"""Regenerate the finite graph certificates directly from TLC, without Quint."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import json
from .oracle import HERE, TLA, digest, state
from .explore import signature
from .replay import FIXED


def certificate(directory, name, model, log_path):
    log = log_path.read_text()
    assert "No error has been found" in log
    count, = re.findall(r"(\d+) distinct states found, 0 states left on queue\.", log)
    states, initial, nodes, edges = [], set(), {}, []
    decode = json.JSONDecoder().raw_decode
    with (directory / (name+".dot")).open() as stream:
        for line in stream:
            if " [label=" not in line:
                continue
            prefix, attrs = line.split(' [label=', 1)
            label, end = decode(attrs)
            if " -> " in prefix:
                source, target = prefix.split(" -> ")
                edges[nodes[source]].append((label, target))
            else:
                fields = state(label)
                if model == "Admission":
                    for field, fixed in FIXED.items():
                        assert fields.pop(field) == fixed, field
                if model == "Cleanup" and fields["ticket"] == []:
                    fields["ticket"] = [False, "-"]
                if 'style = filled' in attrs[end:]:
                    initial.add(len(states))
                assert prefix not in nodes
                nodes[prefix] = len(states)
                states.append(fields)
                edges.append([])
    assert int(count) == len(states) and initial
    for i, outgoing in enumerate(edges):
        edges[i] = sorted({(name, nodes[target]) for name, target in outgoing})
    return dict(states=len(states), edges=sum(map(len, edges)),
                sha256=signature(states, initial, edges))


def dump(directory, name, case, log_path):
    model, mutation = case["model"], case["mutation"]
    # Replace SPECIFICATION by its Init and Next, dropping just the suffix
    # condition WF. Do not stop graph enumeration on a deliberately false check.
    ext = {"Reviewed": "R", "Admission": "A", "Owner": "O"}.get(model, "")
    for module in case["modules"]:
        shutil.copy(TLA / (module+".tla"), directory)
    if mutation:
        diff = (TLA / (mutation+".diff")).resolve()
        target = Path(diff.read_text().splitlines()[0][4:]).name
        subprocess.run(["patch", "--fuzz=0", target, diff], cwd=directory, check=True, timeout=30)
    assert all(digest(directory / (module+".tla")) == h for module, h in case["modules"].items())
    values = case["obligations"]["constants"]
    constants = [f"CONSTANT {k} = {json.dumps(v).upper() if type(v) is bool else json.dumps(v)}"
                 for k, v in values.items()]
    spec = [f"INIT Init{ext}", f"NEXT Next{ext}", *constants, "CHECK_DEADLOCK FALSE"]
    (directory / (name+".cfg")).write_text("\n".join(spec)+"\n")
    with log_path.open("w") as log:
        subprocess.run(["java", "-XX:+UseParallelGC", "-XX:ActiveProcessorCount=2", "-Xmx2g",
                        "-cp", os.environ["TLA2TOOLS"], "tlc2.TLC", "-workers", "1",
                        "-config", name+".cfg", "-dump", "dot,actionlabels", name, model+".tla"],
                       cwd=directory, stdout=log, stderr=subprocess.STDOUT, timeout=600, check=True)


if __name__ == "__main__":
    from .cases import inventory
    evidence, destination = map(Path, sys.argv[1:3])
    destination.mkdir()
    logs = destination/"logs"
    logs.mkdir()
    certificates, instances = {}, {}
    for case in inventory(evidence):
        key = case["graph"]
        identity = (case["model"], case["modules"], case["obligations"]["constants"],
                    case["obligations"]["spec"])
        assert instances.setdefault(key, identity) == identity, key
        if key in certificates:
            continue
        with TemporaryDirectory(dir=destination) as tmp:
            directory = Path(tmp)
            log_path = logs/(key+".log")
            dump(directory, key, case, log_path)
            certificates[key] = certificate(directory, key, case["model"], log_path)
            print(key, certificates[key], flush=True)
    (destination / "graphs.json").write_text(json.dumps(certificates, indent=2, sort_keys=True)+"\n")
    if "--check" in sys.argv:
        assert certificates == json.loads((HERE / "graphs.json").read_text()), "TLC graph inventory differs"
