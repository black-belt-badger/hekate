"""Negative controls exercise the same checks as retained evidence."""
from copy import deepcopy
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import json

from .backend import parameters, fairness
from .collect import observation, write
from .compare import compare, normalize, validate
from .explore import Graph
from .ir import compile_model
from .oracle import EXTRA


def shutdown_controls(by_id, ir, reject):
    # Erase each conjunct separately. All still hold on the original relation,
    # and a stop/dispose swap alone cannot distinguish the five conjuncts.
    original = json.loads((ir/"Shutdown.json").read_bytes())
    clauses = ["release", "stop", "dispose", "frozen", "publication"]
    changes = [("Order", "release"), ("Record", "ticket"), ("CanFinish", "enabledness")]
    for prop, fault in changes + [("StableCallbacks", clause) for clause in clauses]:
        edited = deepcopy(original)
        decl, = [d for d in edited["modules"][0]["declarations"] if d["name"] == prop]
        if prop == "StableCallbacks":
            del decl["expr"]["expr"]["args"][clauses.index(fault)]
        else:
            decl["expr"]["expr"] = dict(kind="bool", value=True)
        case, row = by_id["history/StableCallbacks" if prop == "StableCallbacks" else "history/Shutdown"]
        with TemporaryDirectory() as work:
            path = Path(work)/"Shutdown.json"
            write(path, edited)
            model = compile_model(path, parameters(case)[1])
        required = case["obligations"]
        graph = Graph(model, required["invariants"], required["actions"])
        baseline = row["quint"]
        changed = observation(case, graph, baseline["seconds"], baseline["versions"])
        # Only the executed definition can distinguish these reports.
        expected = deepcopy(baseline)
        expected["checks"][prop]["definition"] = changed["checks"][prop]["definition"]
        assert changed == expected and changed != baseline, prop
        reject("substituted "+prop+" "+fault, lambda: compare(case, row["tlc"], changed, graph),
               f'{case["id"]} Quint {prop} {fault}')


def controls(cases, results, ir):
    by_id = {c["id"]: (c, r) for c, r in zip(cases, results, strict=True)}
    rejected = {}

    def reject(name, operation, reason=""):
        try:
            operation()
        except AssertionError as error:
            assert reason in str(error), (name, error)
            rejected[name] = str(error)
        else:
            raise AssertionError(f"accepted {name}")

    reject("duplicate", lambda: normalize(cases, results[:1]+results))
    reject("omitted", lambda: normalize(cases, results[1:]))
    shutdown_controls(by_id, ir, reject)
    # Preserve the 180 ordered identities, process exits and displayed outcomes.
    case = cases[0]
    name, constants = parameters(case)
    model = compile_model(ir/(name+".json"), constants)
    model["Progress"].remove("Returning")
    checks = case["obligations"]
    incomplete = Graph(model, checks["invariants"], checks["actions"], EXTRA)
    fairness(incomplete, case["graph"], checks)
    damaged = list(results)
    original = results[0]["quint"]
    partial = observation(case, incomplete, original["seconds"], original["versions"])
    assert partial["result"] == original["result"] and "Returning" not in partial["checks"]
    damaged[0] = dict(results[0], quint=partial)
    reject("omitted conjunct", lambda: normalize(cases, damaged), "check/none Quint missing Progress.Returning")

    # Keep every name, including the invoked Progress member. Claimed also
    # holds, but its trigger is different. Exercise response-only drift too.
    model["Progress"].append("Returning")
    model["Returning"] = model["Claimed"]
    reject("substituted Returning", lambda: fairness(incomplete, case["graph"], checks),
           "Returning trigger differs")

    case, row = by_id["reviewed/none"]
    name, constants = parameters(case)
    model = compile_model(ir/(name+".json"), constants)
    finish = model["FinishR"]
    model["FinishR"] = lambda s: (finish(s)[0], model["Leaving"](s)[1])
    reviewed = Graph(model, [], [])
    reject("substituted FinishR", lambda: fairness(reviewed, case["graph"], case["obligations"]),
           "FinishR response differs")

    for name, patch in [("skipped", dict(result="skipped")), ("unknown", dict(result="unknown")),
                        ("error", dict(exit=1)), ("timeout", dict(exit=124))]:
        reject(name, lambda: validate(case, row["tlc"], dict(row["quint"], **patch)), case["id"])
    split = deepcopy(row["quint"])
    split["exploration"]["fairness"] = ["Seal", "Return"]
    reject("split fairness", lambda: validate(case, row["tlc"], split), case["id"])
    swapped = deepcopy(row["quint"])
    checks = swapped["checks"]
    checks["Known"]["definition"] = checks["Compatible"]["definition"]
    reject("wrong executed definition", lambda: validate(case, row["tlc"], swapped),
           "reviewed/none Quint Known executed definition differs")

    key = "history/schedules/TRUE-ok-failed-ok"
    case, row = by_id[key]
    name, constants = parameters(case)
    graph = SimpleNamespace(model=compile_model(ir/(name+".json"), constants), hidden=())
    reject("wrong property", lambda: validate(case, dict(row["tlc"], property="Order"), row["quint"]), key)
    for reason in ("lost witness", "stale trace", "reversed actions", "changed ticket"):
        q = deepcopy(row["quint"])
        result = q["checks"]["ScheduleAbsent"]
        path = result["trace"]
        if reason == "lost witness":
            result.update(result="holds", trace=[])
        elif reason == "stale trace":
            other = by_id["history/schedules/TRUE-ok-ok-ok"][1]
            result["trace"] = other["quint"]["checks"]["ScheduleAbsent"]["trace"]
        elif reason == "reversed actions":
            path[1], path[2] = path[2], path[1]
        else:
            path[-1]["state"]["ticket"][1] = "ok"
        reject(reason, lambda: compare(case, row["tlc"], q, graph), key)
    # Both traces are legal, and need not select the same release outcome.
    case, row = by_id["history/OverlapTicket"]
    name, constants = parameters(case)
    graph.model = compile_model(ir/(name+".json"), constants)
    compare(case, row["tlc"], row["quint"], graph)
    for engine in ("tlc", "quint"):
        modified = deepcopy(row)
        path = (modified["tlc"]["trace"] if engine == "tlc" else
                modified["quint"]["checks"]["StableCallbacks"]["trace"])
        path[-2]["state"]["stop"] = path[-2]["state"]["dispose"]
        reject("unproved swap "+engine, lambda: compare(case, modified["tlc"], modified["quint"], graph), case["id"])
    return rejected
