"""Finite configurations and the complete expected set of counterexamples."""
from collections import Counter
import json
from pathlib import Path
import re

TOTALS = dict(check=17, reviewed=31, admission=27, intake=14, delivery=14,
              owner=15, receipt=13, response=18, cleanup=11, history=50)
PROGRESS = ["Claimed", "Sealed", "Leaving", "Returning"]
FAIRNESS_BASELINES = {"check/none", "reviewed/none"}


def properties(case):
    return [k for kind in ("invariants", "actions", "temporal") for k in case["obligations"][kind]]


def inventory():
    rows = Path(__file__).with_name("cases.tsv").read_text().splitlines()
    cases = []
    for line in rows[1:]:
        key, model, params, mutation, inv, act, live, failures, states, edges = line.split("\t")
        assert re.fullmatch(r"[\w-]+(?:/[\w-]+)+", key), key
        reviewed = model == "Reviewed"
        fair = ("AdvanceR" if reviewed else "Advance") if model in ("Interaction", "Reviewed") else None
        checks = dict(constants=json.loads(params), invariants=inv.split(), actions=act.split(),
                      temporal=live.split(), fairness=fair)
        assert checks["temporal"] == (PROGRESS + ["FinishR"] if reviewed else PROGRESS if fair else []), key
        case = dict(id=key, model=model, mutation=mutation, obligations=checks,
                    violations=set(failures.split()), states=int(states), edges=int(edges))
        names = properties(case)
        assert names and len(names) == len(set(names)) and case["violations"] <= set(names), key
        cases.append(case)
    assert Counter(c["id"].split("/")[0] for c in cases) == TOTALS, "missing model cases"
    assert len({c["id"] for c in cases}) == len(cases), "duplicate model case"
    assert sum(len(properties(c)) for c in cases) == 3419, "incomplete property inventory"
    return cases
