"""Fail closed if a nominally successful stage left incomplete evidence."""
from pathlib import Path
import json
import shlex
import sys


def check_trials(directory, count):
    """Match the compiler proof and both output streams to each runtime failure."""
    controls = set()
    index = 0
    for line in (directory / "executions.jsonl").read_text().splitlines():
        trial = json.loads(line)
        command = tuple(trial["command"])
        compiled = trial["compile"]
        assert compiled and all(compiled), command
        if command == ("./table",):
            assert len(compiled) == 1 and compiled[0].startswith("ghc ")
        else:
            assert command[:2] == ("bash", "test/integration/source.sh")
            assert all(c.startswith("compiled ") and ".hs" in c for c in compiled)
        if trial["exit"] == 0:
            controls.add(command)
            continue
        assert trial["exit"] == 1 and command in controls and trial["edits"], command
        index += 1
        log = directory / f"{index:02}.log"
        prefix = "\n".join([*compiled, shlex.join(command), ""])
        assert log.read_text() == prefix + trial["stdout"] + (trial["stderr"] or ""), log
    assert index == count, directory


def check(out, mode):
    required = ["summary.txt", "run.log", "snapshot.log", "source.sha256", "versions.txt",
                "verification-plan.json", "default-plan.json", "stack-plan.txt",
                "stack-wire-tests.json", "stack--wire-tests.json", "bootstrap.log", "metadata.log"]
    if mode in ("test", "verify"):
        required.extend(["guidance.log", "progress.log", "navigation.log", "workflow.log", "paths.log", "fast.log",
                         "controls.log", "runner-controls/installed/readiness-1.jsonl",
                         "discovery.log", "discovery-restored.log", "off-by-one.diff", "seed",
                         "neighbour.log", "replay.log", "restored.log"])
    if mode in ("package", "verify"):
        required.extend(["archives.sha256", "package.log", "purchase.log", "quick-start.log", "try.log",
                         "stdio-2025-11-25.jsonl", "stdio-2026-07-28.jsonl", "import.api", "joint.api",
                         "protocol.api", "api-settings.txt"])
        for label in ("shared", "client", "server", "joint", "triage"):
            required.extend(f"{label}-{suffix}.json" for suffix in ("plan", "roots", "inputs"))
        for name in ("Display", "Product", "VendorKey"):
            required.append(f"abstract-{name}.log")
        for package in ("hekate-client", "hekate-server", "hekate-shared", "triage"):
            required.append(f"{package}.inventory.json")
        assert len(list((out / "pkg").glob("*.tar.gz"))) == 4
        for diff in ("api.diff", "instances.diff", "protocol-types.diff"):
            assert (out / diff).read_bytes() == b"", diff
    if mode == "verify":
        from quint.audit import audit
        audit(out)
        required.extend(["cases.json", "comparison.json", "comparison.log", "artifact-controls.log",
                         "quint.log", "quint/controls.json",
                         "quint/versions.json", "model-inputs/models.tsv", "model-inputs/package-lock.json"])
        required.extend(["models.tsv", "shutdown.tsv", "models.log", "runners.log", "results.json",
                         "mutations.tsv", "triage/results.jsonl", "triage/negotiation.jsonl"])
        results = json.loads((out / "results.json").read_text())
        assert len({row["runner"] for row in results}) == len(results) == 17
        for row in results:
            name = row["runner"]
            required.extend([name + ".log", name + ".hashes"])
            assert row["exit"] == row["hashCheck"] == 0
            if row["expected"]:
                assert row["detected"] == row["expected"]
                check_trials(out / name, row["expected"])
        required.extend(["reject-Update.log", "reject-Escape.log"])
        for layer, projects in [("installed", ["joint"]), ("triage", ["triage", "joint"])]:
            for project in projects:
                required.extend(f"{layer}/{project}-{kind}.json" for kind in ("plan", "roots", "inputs"))
                assert (out / layer / (project + "-inputs.json")).read_bytes() == (out / (project + "-inputs.json")).read_bytes()
        assert len((out / "mutations.tsv").read_text().splitlines()) == 71
    for name in required:
        path = out / name
        assert path.is_file() and path.stat().st_size, name


if __name__ == "__main__":
    check(Path(sys.argv[1]), sys.argv[2])
