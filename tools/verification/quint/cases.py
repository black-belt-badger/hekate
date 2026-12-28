"""Case identities come exclusively from the pre-port inputs and ordered index."""
from hashlib import sha256
from itertools import product, zip_longest
from pathlib import Path
import json
import subprocess
import sys
import tempfile

from .oracle import CLAUSES, HERE, ROWS, TLA, configuration, digest

TOTALS = dict(check=17, reviewed=31, admission=27, intake=14, delivery=14,
              owner=15, receipt=13, response=18, cleanup=11, history=20)
MISSING = {"TRUE-ok-failed-ok", "TRUE-ok-failed-failed"}
KEYS = ["-".join(x) for x in product(["FALSE", "TRUE"], *([["ok", "failed"]]*3))]
EXTENDS = dict(ShutdownSchedule="Shutdown", Reviewed="Interaction", Admission="Reviewed", Owner="Delivery")
# Computed solely from the frozen 1416779 inputs. Includes all 210 effective configurations,
# module chains, injected changes, TLC arguments, and the 180 ordered identities.
FROZEN = "10d1b09d0d17a145afdfe2a6fbe8715976d91aa7118a2c6d0e9ba7fe1de5b79e"


def variants():
    """Identify edits by the bytes actually presented to TLC."""
    result = {digest(p): None for p in TLA.glob("*.tla")}
    with tempfile.TemporaryDirectory() as work:
        for diff in TLA.glob("*.diff"):
            source = TLA / Path(diff.read_text().splitlines()[0][4:]).name
            target = Path(work) / diff.stem
            subprocess.run(["patch", "--quiet", "--fuzz=0", "-o", target, source, diff],
                           check=True, timeout=10)
            result[digest(target)] = diff.stem
    return result


def expectation(family, label, name, mutation, constants):
    if name in KEYS:
        absent = mutation == "MissingSchedules" and name in MISSING
        return ("unreachable" if absent else "witness", "ScheduleAbsent")
    if name == "noIssue":
        return "unreachable", "NoSuccess"
    if family == "history":
        if name == "Shutdown-overlap":
            return "witness", "NoOverlapDone"
        if not mutation:
            return "universal", None
    if label.endswith(" OK"):
        return "universal", None
    prop = label.split()[-1]
    if family == "check" and label.startswith("PASS reached"):
        prop = "No" + name.capitalize()
    return ("violation" if mutation or constants.get("Fault") != "none" else "witness", prop)


def graph_name(model, mutation, constants):
    if model not in ("Interaction", "Reviewed"):
        return None
    bounds = tuple(constants[key] for key in ("MaxRound", "MaxRetry", "Slots"))
    key = {(3,4,3): "wide", (3,2,4): "four", (1,1,3): "width",
           (3,2,1): "deep", (2,2,2): "combined"}.get(bounds, constants["Fault"])
    return ("check-" if model == "Interaction" else "reviewed-") + ("InspectDiff" if mutation else key)


def template(model):
    return (TLA / (model.removesuffix("Schedule")+".cfg")).read_text().splitlines()


def freeze(out):
    """Keep enough of the original captures to run Quint when TLC stops early."""
    print("case\tmodel\tpatch\theap\tfp\tconfig\tchanged lines (1-based)")
    for case in inventory(out):
        command = case["command"]
        lines = zip_longest(template(case["model"]), case["config"].splitlines(), fillvalue="")
        edits = [[i, new] for i, (old, new) in enumerate(lines, 1) if old != new]
        print(case["id"], case["model"], case["mutation"] or "-", command[1], command[8],
              command[-2], json.dumps(edits), sep="\t")


def frozen_inputs(changes):
    sources = {p.name: digest(p) for p in TLA.glob("*.tla")}
    patches = {name: h for h, name in changes.items() if name}
    for row in (HERE / "instances.tsv").read_text().splitlines()[1:]:
        key, model, patch, heap, fp, cfg, edits = row.split("\t")
        lines = template(model)
        for i, line in json.loads(edits):
            lines[i-1:i] = [line]
        modules = sources.copy()
        if patch != "-":
            diff = (TLA / (patch+".diff")).read_text()
            modules[Path(diff.splitlines()[0][4:]).name] = patches[patch]
        command = ["-XX:+UseParallelGC", heap, "-cp", "$TLA2TOOLS", "tlc2.TLC", "-workers", "1",
                   "-fp", fp, "-cleanup", "-config", cfg, model+".tla"]
        yield key, dict(config="".join(line+"\n" for line in lines if line), sources=modules, command=command)


def arguments(capture):
    args = capture["command"].copy()
    args[args.index("-cp")+1] = "$TLA2TOOLS"
    args[-2] = Path(args[-2]).name
    return args


def inputs(out):
    rows = ROWS.read_text().splitlines()
    assert len(set(rows)) == 180
    if out is not None:
        assert (out / "models.tsv").read_bytes() == ROWS.read_bytes()
    assert [r.split("\t")[0] for r in rows] == [k for k, n in TOTALS.items() for _ in range(n)]
    changes = variants()
    frozen = iter(frozen_inputs(changes)) if out is None else None
    for number, row in enumerate(rows, 1):
        family, label, filename = row.split("\t")
        paths = [filename] if filename.endswith(".log") else [
            f'{filename.split("/")[0]}/{key}.log' for key in KEYS]
        for path in paths:
            raw = Path(family) / path
            meta = raw.with_suffix(".json")
            if frozen is None:
                capture = json.loads((out / meta).read_text())
            else:
                key, capture = next(frozen)
                assert key == str(raw.with_suffix("")), key
            args = arguments(capture)
            model = Path(args[-1]).stem
            modules = {}
            source = model
            while source:
                modules[source] = capture["sources"][source+".tla"]
                source = EXTENDS.get(source)
            edits = [changes[h] for h in modules.values() if changes[h]]
            assert len(edits) <= 1
            mutation = edits[0] if edits else None
            cfg = capture["config"]
            checks = configuration(cfg)
            constants = checks["constants"]
            expected, prop = expectation(family, label, raw.stem, mutation, constants)
            if prop:
                assert prop in checks["invariants"] + checks["actions"], (raw, prop)
            yield dict(number=number, row=row, family=family, id=str(raw.with_suffix("")),
                       model=model, config=cfg, mutation=mutation, fault=constants.get("Fault", "none"),
                       modules=modules, command=args, expected=expected, property=prop,
                       obligations=checks, graph=graph_name(model, mutation, constants),
                       raw=str(raw), capture=str(meta))
    if frozen is not None:
        assert next(frozen, None) is None, "extra frozen case"


def fingerprint(cases):
    return sha256(json.dumps(cases, sort_keys=True).encode()).hexdigest()


def inventory(out=None):
    cases = list(inputs(out))
    assert len({c["id"] for c in cases}) == len(cases) == 210
    assert fingerprint(cases) == FROZEN, "effective TLC inputs differ from 1416779"
    for case in cases:
        checks = case["obligations"]
        if case["graph"] is None:
            settings = [f"{k}={v}" for k, v in sorted(checks["constants"].items())]
            case["graph"] = "-".join([case["model"], case["mutation"] or "original", *settings])
        checks["leadsTo"] = {name: expr for expr, name in CLAUSES.items() if name in checks["temporal"]}
        case["bounds"] = {k: v for k, v in checks["constants"].items() if type(v) is int}
        case["bounds"]["domain"] = case["model"] + ".tla"
    return cases


if __name__ == "__main__":
    freeze(Path(sys.argv[1]))
