"""Regenerate the finite graph certificates directly from TLC, without Quint."""
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
import json
from .oracle import TLA, state
from .explore import signature


def certificate(directory, name):
    log = (directory / (name+".log")).read_text()
    assert "No error has been found" in log
    count, = re.findall(r"(\d+) distinct states found, 0 states left on queue\.", log)
    states, initial, nodes, edges = [], set(), {}, []
    with (directory / (name+".dot")).open() as stream:
        for line in stream:
            if " [label=" not in line:
                continue
            prefix, attrs = line.split(' [label="', 1)
            if " -> " in prefix:
                source, target = prefix.split(" -> ")
                label = attrs.split('"', 1)[0].split("(")[0]
                edges[nodes[source]].append((label, target))
            else:
                body = re.split('",(?:tooltip|style)', attrs, 1)[0]
                # The DOT label contains escaped quotes, backslashes and newlines.
                fields = state(json.loads('"' + body + '"'))
                if 'style = filled' in line:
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


def dump(directory, name, model, config, mutation):
    # Replace SPECIFICATION by its Init and Next, dropping just the suffix
    # condition WF. Do not stop graph enumeration on a deliberately false check.
    ext = "R" if model == "Reviewed" else ""
    for file in ("Interaction.tla", "Reviewed.tla"):
        shutil.copy(TLA / file, directory)
    if mutation:
        assert mutation == "Reviewed"
        subprocess.run(["patch", "--fuzz=0", "Reviewed.tla", (TLA / "Reviewed.diff").resolve()],
                       cwd=directory, check=True, timeout=30)
    text = config.split("CHECK_DEADLOCK")[0].split("\n", 1)[1]
    (directory / (name+".cfg")).write_text(f"INIT Init{ext}\nNEXT Next{ext}\n{text}CHECK_DEADLOCK FALSE\n")
    with (directory / (name+".log")).open("w") as log:
        subprocess.run(["java", "-XX:+UseParallelGC", "-XX:ActiveProcessorCount=2", "-Xmx2g",
                        "-cp", os.environ["TLA2TOOLS"], "tlc2.TLC", "-workers", "1",
                        "-config", name+".cfg", "-dump", "dot,actionlabels", name, model+".tla"],
                       cwd=directory, stdout=log, stderr=subprocess.STDOUT, timeout=600, check=True)


if __name__ == "__main__":
    from .cases import inventory
    evidence, destination = map(Path, sys.argv[1:])
    destination.mkdir()
    certificates = {}
    for case in inventory(evidence):
        key = case.get("graph")
        if key and key not in certificates:
            dump(destination, key, case["model"], case["config"], case["mutation"])
            certificates[key] = certificate(destination, key)
            print(key, certificates[key], flush=True)
    (destination / "graphs.json").write_text(json.dumps(certificates, indent=2, sort_keys=True)+"\n")
