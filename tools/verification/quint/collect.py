"""Check every configured property and retain counterexamples."""
from pathlib import Path
from time import monotonic
import json
import os
import shutil
import subprocess
import sys
import traceback

from .backend import groups, parameters, solve
from .cases import inventory, properties
from .replay import publication, replay


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, sort_keys=True, indent=2)+"\n")


def observation(case, graph, seconds, versions):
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


def validate(case, result, graph=None):
    key = case["id"]
    expected = case["violations"]
    assert result["id"] == key and result["exit"] == 0, key
    checks = result["checks"]
    stats = result["exploration"]
    for name in properties(case):
        want = "violated" if name in expected else "holds"
        check = checks.get(name, {})
        got = check.get("result", "missing")
        if got != want:
            raise ValueError(f"{key} {name} expected {want}, observed {got}")
        action = name in case["obligations"]["actions"]
        total = stats["nonstuttering"] if action else case["states"]
        assert check["tested"] == total > 0, (key, name, "incomplete exploration")
        if got == "violated" and name not in case["obligations"]["temporal"]:
            path = check["trace"]
            assert path, (key, name)
            if graph is not None:
                replay(case, graph.model, graph.hidden, path, name)
            if case["model"].startswith("Shutdown"):
                publication(case, path, name)
    assert set(checks) == set(properties(case)), key
    assert result["result"] == ("violated" if expected else "holds"), key
    for field in ("states", "edges", "pending"):
        want = case.get(field, 0)
        if stats[field] != want:
            raise ValueError(f"{key} {field} expected {want}, observed {stats[field]}")


def audit(out):
    cases = inventory()
    folder = out/"quint/results"
    files = {folder/(case["id"]+".json") for case in cases}
    assert set(folder.rglob("*.json")) == files, "incomplete case results"
    for case in cases:
        validate(case, json.loads((folder/(case["id"]+".json")).read_text()))


def collect(out):
    cases = inventory()
    ir, versions, errors = typecheck(out, cases)
    for group in groups(cases):
        name, _ = parameters(group[0])
        case = group[0]
        try:
            if name in errors:
                raise RuntimeError(f"see {ir}/{name}.log: {errors[name]}")
            graph, seconds = solve(group, ir)
            for case in group:
                result = observation(case, graph, seconds, versions)
                write(out/"quint/results"/(case["id"]+".json"), result)
                validate(case, result, graph)
                print("PASS", case["id"], len(result["checks"]), "checks")
            del graph
        except Exception as error:
            write(out/"quint/failure.json", dict(id=case["id"], error=str(error), detail=traceback.format_exc()))
            sys.exit(f'FAIL {case["id"]}: {error} (see {out}/quint/failure.json)')
    audit(out)
    print(f"PASS {len(cases)} Quint cases, {sum(len(properties(c)) for c in cases)} checks")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("assertions required")
    collect(Path(sys.argv[1]))
