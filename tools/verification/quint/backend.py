"""One fixed point per distinct instance. Share it across added witnesses."""
from collections import defaultdict
import json
from time import monotonic

from .explore import Graph, project, signature
from .ir import compile_model
from .replay import tlc_label
from .oracle import EXTRA, HERE, PROGRESS, predicates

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


def graph_receipt(g, model):
    if "graph" not in g.summary:
        count = 0

        def labelled_edges():
            nonlocal count
            for i, outgoing in enumerate(g.edges):
                labels = {(tlc_label(model, label, g.states[i], g.states[j]), j)
                          for label, j in outgoing}
                count += len(labels)
                yield labels

        fingerprint = signature((project(s, g.hidden) for s in g.states), g.initial, labelled_edges())
        g.summary["graph"] = dict(states=len(g.states), edges=count, sha256=fingerprint)
    return g.summary["graph"]


def fairness(g, key, checks):
    """Match both enabledness and occurrence of the whole nonstuttering action."""
    relation = checks["fairness"]
    assert g.model["Fair"] == relation, (key, relation)
    for i, outgoing in enumerate(g.edges):
        expected = {j for label, j in outgoing if j != i and
                    (label == "AdvanceR" if relation == "AdvanceR" else label not in ENVIRONMENT)}
        assert expected == g.advance[i], (key, i, relation)
    actual = graph_receipt(g, "Reviewed" if relation == "AdvanceR" else "Interaction")
    assert actual == json.loads((HERE / "graphs.json").read_text())[key], (key, actual)
    g.summary.update(graph=actual, fairness=relation, enabled=sum(map(bool, g.advance)),
                     occurrences=sum(map(len, g.advance)))
    clauses = g.model["Progress"] + (["FinishR"] if relation == "AdvanceR" else [])
    assert len(clauses) == len(set(clauses)), (key, clauses)
    for clause in clauses:
        g.progress(clause, expected=predicates(checks["leadsTo"][clause]))
    if key in ("check-none", "reviewed-none"):
        # Fairness filters infinite paths, never initial states or successors.
        # Solve the *same* graph again with only that suffix constraint removed.
        control = g.progress(PROGRESS[0], fairness=False)
        assert control["result"] == "violated"
        g.summary["withoutFairness"] = dict(graph=actual, clause=PROGRESS[0], **control)


def solve(cases, directory):
    start = monotonic()
    first = cases[0]
    name, constants = parameters(first)
    model = compile_model(directory / (name+".json"), constants)
    hidden = {"Interaction": EXTRA, "Delivery": OWNER}.get(first["model"], ())
    checks = first["obligations"]
    def combined(kind):
        return sorted({prop for case in cases for prop in case["obligations"][kind]})
    g = Graph(model, combined("invariants"), combined("actions"), hidden)
    if checks["fairness"]:
        fairness(g, first["graph"], checks)
    seconds = monotonic()-start
    print(first["id"], g.summary["states"], "states", round(seconds, 2), "s", flush=True)
    return g, seconds
