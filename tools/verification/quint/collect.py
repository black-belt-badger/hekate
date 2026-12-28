"""Retain each independent Quint observation before reconciling either suite."""
from pathlib import Path
from time import monotonic
import json
import os
import shutil
import subprocess
import sys
import traceback

from .backend import graph_receipt, groups, parameters, solve
from .cases import inventory


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, sort_keys=True, indent=2)+"\n")


def properties(case):
    return [k for kind in ("invariants", "actions", "temporal") for k in case["obligations"][kind]]


def observation(case, graph, seconds, versions):
    graph_receipt(graph, case["model"])
    checks = {name: graph.checks[name] for name in properties(case) if name in graph.checks}
    violated = [name for name, result in checks.items() if result["result"] == "violated"]
    return dict(id=case["id"], seconds=seconds, versions=versions, exit=0,
                result="violated" if violated else "holds", checks=checks, exploration=graph.summary)


def typecheck(out, cases):
    folder = out / "quint"
    ir = folder / "ir"
    ir.mkdir(parents=True)
    versions = dict(backend="hekate-finite-v1", python=sys.version.split()[0],
                    node=subprocess.check_output(["node", "--version"], text=True, timeout=30).strip(),
                    quint=subprocess.check_output([os.environ["QUINT"], "--version"], text=True, timeout=30).strip())
    assert versions["node"] == "v24.22.3" and versions["quint"] == "0.35.1"
    write(folder/"versions.json", versions)
    errors = {}
    for name in sorted({parameters(c)[0] for c in cases}):
        src = Path("docs/developer/formal/quint") / (name+".qnt")
        command = [os.environ["QUINT"], "typecheck", "--out", ir/(name+".json"), src]
        print(*command, flush=True)
        start = monotonic()
        with (ir/(name+".log")).open("w") as log:
            try:
                shutil.copy(src, ir)
                subprocess.run(command, timeout=120, check=True, stdout=log, stderr=subprocess.STDOUT)
            except (OSError, subprocess.SubprocessError) as error:
                errors[name] = dict(result="failed", error=repr(error), seconds=monotonic()-start)
                traceback.print_exc(file=log)
    return ir, versions, errors


def collect(out):
    cases = inventory()
    ir, versions, errors = typecheck(out, cases)
    failed = []
    for group in groups(cases):
        name, _ = parameters(group[0])
        failure = errors.get(name)
        graph = None
        if not failure:
            start = monotonic()
            try:
                graph, seconds = solve(group, ir)
            except Exception as error:
                traceback.print_exc()
                failure = dict(result="failed", error=repr(error), seconds=monotonic()-start)
        for case in group:
            key = case["id"]
            if failure:
                failed.append(key)
                result = dict(id=key, versions=versions, **failure)
            else:
                result = observation(case, graph, seconds, versions)
            write(out/"quint/results"/(key+".json"), result)
        del graph
    if failed:
        print("Quint failed", *failed, file=sys.stderr)
    return int(bool(failed))


if __name__ == "__main__":
    if not __debug__:
        sys.exit("assertions required")
    sys.exit(collect(Path(sys.argv[1])))
