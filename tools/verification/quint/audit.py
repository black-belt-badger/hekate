"""Reconcile raw evidence, normalized output and the exact hosted checkout."""
from pathlib import Path
from tempfile import TemporaryDirectory
import json
import re
import subprocess
import sys

from .cases import KEYS, MISSING, TOTALS, inventory
from .collect import typecheck
from .compare import normalize, paired
from .controls import controls
from .oracle import HERE, ROWS, TLA, digest


def read(path):
    return json.loads(path.read_bytes())


def files(root):
    paths = {}
    for path in root.rglob("*"):
        assert not path.is_symlink(), path
        if path.is_file():
            paths[path.relative_to(root)] = digest(path)
    return paths


def replay_inputs(out, ir):
    expected = {Path(p.name): digest(p) for p in
                (ROWS, HERE/"instances.tsv", HERE/"graphs.json", HERE/"safety.tsv",
                 HERE/"package.json", HERE/"package-lock.json")}
    for folder in (TLA, TLA.parent/"quint"):
        expected.update({folder.name/path: h for path, h in files(folder).items()})
    assert files(out/"model-inputs") == expected, "model-inputs differ from the tested tree"
    # This includes the source copies and the (possibly empty) compiler logs.
    # Only the freshly compiled IR is ever evaluated during artifact replay.
    assert files(out/"quint/ir") == files(ir), "Quint IR or compiler logs differ from fresh typecheck"


def stage_evidence(out, versions):
    tools = (out/"versions.txt").read_text().splitlines()
    for version in (versions["quint"], versions["node"], "Python "+versions["python"]):
        assert version in tools, version
    for path in [*HERE.glob("*.py"), HERE/"package-lock.json"]:
        assert f"{digest(path)}  tools/verification/quint/{path.name}" in tools, path
    summary = (out/"summary.txt").read_text()
    for stage in ("models", "graphs", "quint", "comparison"):
        assert re.search(rf"^{stage} elapsed=[\d.]+s ", summary, re.M), stage
        assert (out/(stage+".log")).stat().st_size, stage
    graphs = read(out/"tlc-graphs/graphs.json")
    assert graphs == read(HERE/"graphs.json")
    logs = out/"tlc-graphs/logs"
    assert {p.stem for p in logs.glob("*.log")} == graphs.keys()
    for key, certificate in graphs.items():
        text = (logs/(key+".log")).read_text()
        assert "No error has been found" in text, key
        assert f' {certificate["states"]} distinct states found, 0 states left on queue.' in text, key
    assert "PASS all 180 tagged outcomes" in (out/"models.log").read_text()
    assert "PASS 180 ordered dual outcomes" in (out/"comparison.log").read_text()
    for family in TOTALS:
        log = (out/(family+"-model.log")).read_text().splitlines()
        expected = [r.split("\t")[1] for r in ROWS.read_text().splitlines() if r.startswith(family+"\t")]
        assert [line for line in log if line.startswith("PASS ")] == expected, family
    assert (out/"history/schedules-control/missing").read_text().splitlines() == [k for k in KEYS if k in MISSING]
    table = ["first\trelease\tstop\tdispose\tcandidate\tcontrol"]
    for key in KEYS:
        first, *results = key.split("-")
        table.append("\t".join(["stop" if first == "TRUE" else "release", *results, "published",
                                "missing" if key in MISSING else "published"]))
    assert (out/"shutdown.tsv").read_text().splitlines() == table


def outcomes(row):
    """Compare every check and coverage count. Valid existential paths may differ."""
    tlc, quint = row["tlc"], row["quint"]
    checks = {name: {k: v for k, v in check.items() if k != "trace"}
              for name, check in quint["checks"].items()}
    exploration = quint["exploration"].copy()
    if "withoutFairness" in exploration:
        exploration["withoutFairness"] = {k: v for k, v in exploration["withoutFairness"].items()
                                         if k != "prefix"}
    return (tlc["version"], tlc["result"], tlc["property"], tlc["checks"], tlc["fairness"],
            tlc["completeStates"], quint["result"], checks, exploration)


def replay_artifact(out, cases, ir, versions):
    replay_inputs(out, ir)
    assert not (out/"quint/failure.json").exists()
    assert cases == inventory(out) == read(out/"cases.json")
    saved = read(out/"quint/versions.json")
    for key in ("backend", "node", "quint"):
        assert saved[key] == versions[key], key
    stage_evidence(out, saved)
    assert files(out/"quint/results").keys() == {Path(c["id"]+".json") for c in cases}
    results = [paired(out, case, ir) for case in cases]
    assert normalize(cases, results) == read(out/"comparison.json"), "comparison differs from raw evidence"
    assert all(r["quint"]["versions"] == saved for r in results)
    assert read(out/"quint/controls.json") == controls(cases, results, ir), "incomplete or changed controls"
    return {r["id"]: outcomes(r) for r in results}


def agreement(results, reference):
    assert results.keys() == reference.keys()
    for key, result in results.items():
        assert result == reference[key], f"{key} differs from local outcomes"


def audit(out, local=None):
    required = {"changed_coverage", "changed_input", "discrepancy", "incomplete_controls",
                "missing_compiler_log", "missing_expire", "quint_failure", "substituted_ir", "tlc_failure",
                "substituted_order", "substituted_record", "substituted_callbacks", "substituted_helper"}
    for bundle in (out, local):
        if bundle is None:
            continue
        log = (bundle/"artifact-controls.log").read_text()
        passed = re.findall(r"^test_(\w+) \(.*\) \.\.\. ok$", log, re.M)
        assert log.rstrip().endswith("OK") and sorted(passed) == sorted(required), "artifact controls"
    cases = inventory()
    with TemporaryDirectory() as work:
        ir, versions, errors = typecheck(Path(work), cases)
        assert not errors, errors
        results = replay_artifact(out, cases, ir, versions)
        if local is not None:
            agreement(results, replay_artifact(local, cases, ir, versions))
        return results


def hosted(download, local, head, tested):
    def git(*args):
        return subprocess.check_output(["git", *args], timeout=60).decode()
    assert git("rev-parse", "HEAD").strip() == tested
    assert not git("status", "--porcelain")
    assert git("rev-parse", head+"^{commit}").strip() == head
    for out in (download, local):
        summary = (out / "summary.txt").read_text()
        assert "PASS verify\n" in summary and re.search(r"^exit=0 seconds=\d+$", summary, re.M)
        assert f"revision={tested} " in summary
        manifest = (out / "source.sha256").read_text().splitlines()
        assert sorted(manifest) == sorted(digest(Path(p))+"  "+p for p in git("ls-files").splitlines())
    summary = (download / "summary.txt").read_text().splitlines()
    for entry in ("head="+head, "tested="+tested, "checks=success"):
        assert entry in summary, entry
    audit(download, local)
    print("PASS exact tested tree, raw replay and local agreement", tested)


if __name__ == "__main__":
    if not __debug__:
        sys.exit("assertions required")
    hosted(Path(sys.argv[1]), Path(sys.argv[2]), *sys.argv[3:])
