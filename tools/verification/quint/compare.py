"""Reconcile both suites, retaining every case even when a stage fails."""
from collections import defaultdict
from pathlib import Path
from types import SimpleNamespace
import json
import re
import sys

from .backend import EXTRA, OWNER, parameters
from .cases import KEYS, MISSING, arguments, inventory
from .collect import collect, properties, write
from .ir import compile_model
from .oracle import HERE, PROGRESS, digest, trace
from .replay import publication, replay
from .safety import verify as verify_safety


def observed_tlc(out, case):
    path = out / case["raw"]
    meta = json.loads((out / case["capture"]).read_bytes())
    assert arguments(meta) == case["command"] and meta["config"] == case["config"], path
    for module, expected in case["modules"].items():
        assert meta["sources"][module+".tla"] == expected, path
    if case["family"] != "history":
        assert path.with_suffix(".cfg").read_bytes() == case["config"].encode(), path
    log = path.read_text()
    assert meta["sha256"] == digest(path) and meta["seconds"] > 0, path
    version, = re.findall(r"^TLC2 Version (.+)$", log, re.M)
    prop = None
    checks = case["obligations"]
    if meta["exit"] == 0:
        assert "Model checking completed. No error has been found." in log and "Error:" not in log, path
        count, = re.findall(r"^\d+ states generated, (\d+) distinct states found, 0 states left on queue\.$", log, re.M)
        if checks["temporal"]:
            assert f'Checking {len(checks["temporal"])} branches of temporal properties for the complete state space' in log
        verdict = "holds"
    else:
        (kind, prop), = re.findall(r"^Error: (Invariant|Action property) (\w+) is violated(?:\.| by the initial state:)$",
                                log, re.M)
        action = kind == "Action property"
        assert meta["exit"] == (13 if action else 12), path
        assert prop in checks["actions" if action else "invariants"], path
        verdict, count = "violated", None
    states = trace(log)
    assert bool(states) == bool(prop), path
    return dict(result=verdict, property=prop, trace=states, seconds=meta["seconds"], exit=meta["exit"],
                raw=case["raw"], sha256=meta["sha256"], version=version,
                completeStates=int(count) if count else None,
                checks={k: ("violated" if k == prop else "stopped" if prop else "holds")
                        for k in properties(case)}, fairness=checks["fairness"])


def validate(case, tlc, quint, model=None):
    """Check all the proof obligations, including those absent from the PASS label."""
    key, prop = case["id"], case["property"]
    checks, required = quint["checks"], case["obligations"]
    summary = quint["exploration"]
    assert quint["id"] == key and quint["exit"] == 0 and quint["seconds"] > 0, key
    assert summary["states"] >= summary["initial"] > 0 and summary["pending"] == 0, key
    names = set(properties(case))
    for engine, supplied in [("Quint", checks), ("TLC", tlc["checks"])]:
        for missing in names - supplied.keys():
            clause = "Progress."+missing if missing in PROGRESS else missing
            raise AssertionError(f"{key} {engine} missing {clause}")
        assert names == supplied.keys(), (key, engine)
    verify_safety(case, parameters(case)[0], checks, model)
    assert summary.get("fairness") == required["fairness"] == tlc["fairness"], key
    if case["graph"]:
        expected = json.loads((HERE / "graphs.json").read_text())[case["graph"]]
        assert summary["graph"] == expected and summary["states"] == expected["states"], key
        assert summary["edges"] == expected["edges"] and summary["enabled"] > 0 and summary["occurrences"] > 0, key
    violations = set()
    for name, check in checks.items():
        assert check["result"] in ("holds", "violated"), (key, name)
        expected = summary["nonstuttering"] if name in required["actions"] else summary["states"]
        assert check["tested"] == expected > 0, (key, name)
        if name in required["temporal"]:
            assert check["predicateStates"] == expected, (key, name)
            assert check["triggers"] <= check["antecedents"] <= expected, (key, name)
            assert 0 <= check["responses"] <= expected - check["suffix"], (key, name)
            assert check["triggers"] > 0 and check["suffix"] >= check["triggers"], (key, name)
            assert (check["result"] == "holds") == (check["disabled"] == check["internalAdvance"] == 0), (key, name)
        else:
            assert bool(check.get("trace")) == (check["result"] == "violated"), (key, name)
        if check["result"] == "violated":
            violations.add(name)
    positive = case["expected"] in ("universal", "unreachable")
    expected_property = None if positive else prop
    assert tlc["property"] == expected_property, (key, tlc["property"], expected_property)
    assert tlc["result"] == quint["result"] == ("holds" if positive else "violated"), (
        key, tlc["result"], quint["result"], sorted(violations))
    assert tlc["exit"] == (0 if positive else 13 if prop in required["actions"] else 12), key
    assert tlc["checks"] == {p: ("holds" if positive else "violated" if p == prop else "stopped")
                              for p in names}, key
    if positive:
        assert not violations and summary["states"] == tlc["completeStates"], (key, violations, summary)
    else:
        assert prop in violations, (key, prop, violations)
        if case["expected"] == "witness":
            assert violations == {prop}, (key, violations)


def compare(case, tlc, quint, graph):
    model = graph.model
    validate(case, tlc, quint, model)
    hidden = graph.hidden
    if tlc["trace"]:
        replay(case, model, hidden, tlc["trace"], True, tlc["property"])
    for name, result in quint["checks"].items():
        if "trace" in result:
            replay(case, model, hidden, result["trace"], False, name)
    prop = case["property"]
    if prop in ("ScheduleAbsent", "NoOverlapDone", "StableCallbacks") and tlc["trace"]:
        left = publication(case, tlc["trace"])
        right = publication(case, quint["checks"][prop]["trace"])
        if prop != "StableCallbacks":
            assert left == right, case["id"]
        return dict(tlc=left, quint=right)
    if case["graph"] in ("check-none", "reviewed-none"):
        summary = quint["exploration"]
        control = summary["withoutFairness"]
        states = replay(case, model, hidden, control["prefix"], False)
        last = states[-1]
        assert control["graph"] == summary["graph"] and control["cycle"] == ["Stutter"]
        assert model[control["clause"]](last) == (True, False)
        assert any(t != last for _, t in model[model["Fair"]](last))
        assert control["enabled"] and not control["occurs"] and control["result"] == "violated"
    return None


def normalize(cases, results, *, allow_failures=False):
    assert [r["id"] for r in results] == [c["id"] for c in cases], "missing, duplicate or reordered cases"
    rows = []
    grouped = defaultdict(list)
    for case, result in zip(cases, results, strict=True):
        if result["status"] == "passed":
            validate(case, result["tlc"], result["quint"])
        else:
            assert allow_failures and result["status"] in ("failed", "unavailable"), (
                case["id"], result.get("error"))
        grouped[case["number"]].append(result)
    assert list(grouped) == list(range(1,181))
    for n, children in grouped.items():
        if len(children) == 1:
            rows.append(children[0])
            continue
        assert [x["id"].split("/")[-1] for x in children] == KEYS
        statuses = {x["status"] for x in children}
        status = "failed" if "failed" in statuses else "unavailable" if "unavailable" in statuses else "passed"
        counts = {}
        for engine in ("tlc", "quint"):
            if status != "passed":
                # Never turn an absent trace into an unreachable schedule.
                counts[engine] = dict(observed=sum(x[engine]["result"] in ("holds", "violated")
                                                   for x in children))
                continue
            missing = {x["id"].split("/")[-1] for x in children if x[engine]["result"] == "holds"}
            assert missing == (MISSING if n == 180 else set())
            counts[engine] = dict(witnesses=16-len(missing), unreachable=sorted(missing),
                                  seconds=sum(x[engine]["seconds"] for x in children))
        first = children[0]
        rows.append(dict(number=n, row=first["row"], family="history", model=first["model"],
                         mutation=first["mutation"], expected="14 witnesses" if n == 180 else "16 witnesses",
                         status=status, children=children, **counts))
    return rows


def paired(out, case, ir):
    key = case["id"]
    raw = Path("quint/results") / (key+".json")
    row = dict(case, quintRaw=str(raw))
    try:
        row["tlc"] = observed_tlc(out, case)
    except Exception as error:
        missing = not (out / case["raw"]).exists() and not (out / case["capture"]).exists()
        row["tlc"] = dict(result="unavailable" if missing else "failed", error=repr(error))
    try:
        row["quintSha256"] = digest(out/raw)
        quint = json.loads((out/raw).read_bytes())
        assert quint["id"] == key and quint["result"] in ("holds", "violated", "failed"), key
        row["quint"] = quint
    except Exception as error:
        row["quint"] = dict(result="failed" if (out/raw).exists() else "unavailable", error=repr(error))
    outcomes = {row[engine]["result"] for engine in ("tlc", "quint")}
    if "failed" in outcomes or "unavailable" in outcomes:
        row["status"] = "failed" if "failed" in outcomes else "unavailable"
        return row
    try:
        name, constants = parameters(case)
        model = compile_model(ir/(name+".json"), constants)
        hidden = {"Interaction": EXTRA, "Delivery": OWNER}.get(case["model"], ())
        graph = SimpleNamespace(model=model, hidden=hidden)
        row["publication"] = compare(case, row["tlc"], row["quint"], graph)
        row["status"] = "passed"
    except Exception as error:
        row.update(status="failed", error=repr(error))
    return row


def report(out, tlc_status, quint_status):
    from .controls import controls
    cases = inventory()
    write(out/"cases.json", cases)
    ir = out / "quint/ir"
    results = [paired(out, case, ir) for case in cases]
    rows = normalize(cases, results, allow_failures=True)
    write(out/"comparison.json", rows)
    failed = [r["id"] for r in results if r["status"] != "passed"]
    if failed or tlc_status or quint_status:
        detail = next((r["error"] for r in results if "error" in r), "")
        raise RuntimeError(f"TLC exit {tlc_status}, Quint exit {quint_status}, failed or unavailable: {failed} {detail}")
    assert inventory(out) == cases
    write(out/"quint/controls.json", controls(cases, results, ir))
    print("PASS 180 ordered dual outcomes, 32 schedules and comparison controls")


def run(out):
    try:
        status = collect(out)
    except Exception as error:
        print("Quint collection failed", repr(error), file=sys.stderr)
        status = 1
    report(out, 0, status)


if __name__ == "__main__":
    if not __debug__:
        sys.exit("assertions required")
    root = Path(sys.argv[1])
    try:
        if len(sys.argv) == 2:
            run(root)
        else:
            report(root, *map(int, sys.argv[2:]))
    except Exception as error:
        write(root/"quint/failure.json", dict(status="unsupported or failed", error=repr(error)))
        raise
