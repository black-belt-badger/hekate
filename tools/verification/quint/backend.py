"""One fixed point per distinct instance. Share it across added witnesses."""
from collections import defaultdict
import json
from time import monotonic

from .explore import Graph, project, signature
from .ir import compile_model
from .cases import PROGRESS
from .safety import shutdown

EXTRA = "remote bound seen outcome settled bad receipt".split()
MODELS = {"ShutdownSchedule": "Shutdown", "Reviewed": "Interaction", "Owner": "Delivery"}
OWNER = "scope reason pending hits propagated duringRelease".split()
ENVIRONMENT = {"Grant", "Start", "Discard", "Leave", "Rotate", "Refuse"}


def parameters(case):
    model = case["model"]
    constants = dict(case["obligations"]["constants"], Mutation=case["mutation"] or "")
    constants.update(Reviewed=model == "Reviewed", Owner=model == "Owner")
    if model == "Shutdown":
        constants.update(StopFirst=False, ReleaseResult="", StopResult="", DisposeResult="")
    return MODELS.get(model, model), constants


def groups(cases):
    result = defaultdict(list)
    for case in cases:
        key = json.dumps(parameters(case), sort_keys=True)
        result[key].append(case)
    return list(result.values())


# Check both sides of each progress property on every reachable state.
PREDICATES = {
    "Claimed": (lambda s: s.claimed, lambda s: not s.claimed),
    "Sealed": (lambda s: s.sealed, lambda s: s.phase in {"Stopped", "Finished"}),
    "Leaving": (lambda s: s.owner == "leaving", lambda s: s.owner == "gone"),
    "Returning": (lambda s: s.worker == "returning", lambda s: s.worker in {"idle", "joined"}),
    "FinishR": (lambda s: s.owner == "gone", lambda s: s.settled != "open"),
}


def fairness(g, key, checks):
    """Match both enabledness and occurrence of the whole nonstuttering action."""
    relation = checks["fairness"]
    assert g.model["Fair"] == relation, (key, relation)
    for i, outgoing in enumerate(g.edges):
        expected = {j for label, j in outgoing if j != i and
                    (label == "AdvanceR" if relation == "AdvanceR" else label not in ENVIRONMENT)}
        assert expected == g.advance[i], (key, i, relation)
    g.summary.update(fairness=relation, enabled=sum(map(bool, g.advance)),
                     occurrences=sum(map(len, g.advance)))
    clauses = g.model["Progress"] + (["FinishR"] if relation == "AdvanceR" else [])
    assert clauses == checks["temporal"], (key, "expected", checks["temporal"], "observed", clauses)
    for clause in clauses:
        g.progress(clause, expected=PREDICATES[clause])
    if key in ("check/none", "reviewed/none"):
        # Fairness filters infinite paths, never initial states or successors.
        # Solve the *same* graph again with only that suffix constraint removed.
        control = g.progress(PROGRESS[0], fairness=False)
        assert control["result"] == "violated"
        g.summary["withoutFairness"] = dict(clause=PROGRESS[0], **control)


def load_model(case, directory):
    name, constants = parameters(case)
    model = compile_model(directory / (name+".json"), constants)
    hidden = {"Interaction": EXTRA, "Delivery": OWNER}.get(case["model"], ())
    return model, hidden


def solve(cases, directory):
    start = monotonic()
    first = cases[0]
    model, hidden = load_model(first, directory)
    checks = first["obligations"]
    def combined(kind):
        return sorted({prop for case in cases for prop in case["obligations"][kind]})
    g = Graph(model, combined("invariants"), combined("actions"), hidden)
    if first["model"] in ("Shutdown", "ShutdownSchedule"):
        for case in cases:
            shutdown(case, model)
    if checks["fairness"]:
        fairness(g, first["id"], checks)
    assert len(g.edges) == len(g.states)
    g.summary["sha256"] = signature((project(s) for s in g.states), g.initial, g.edges)
    seconds = monotonic()-start
    print(first["id"], g.summary["states"], "states", round(seconds, 2), "s", flush=True)
    return g, seconds
