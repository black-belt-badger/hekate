"""Disjoint local projects, each containing exactly its own unpacked dependencies."""
from pathlib import Path
import json
import os
import subprocess
import sys


shared, client, server = ("hekate-" + name for name in ("shared", "client", "server"))
projects = {"shared": [shared], "client": [shared, client], "server": [shared, server],
            "triage": [shared, client, "triage"], "joint": [shared, client, server]}


def build(record, work, out, label):
    root = work / label
    root.mkdir()
    packages = projects[label]
    digests = {}
    for name in packages:
        result = subprocess.check_output(
            [Path(__file__).parent / "haskell/unpack", record, name, root / name])
        observed = json.loads(result)
        expected = json.loads((record / f"{name}.inventory.json").read_text())
        assert observed == expected, name
        digests[name] = observed["sha256"]
    (out / f"{label}-inputs.json").write_text(json.dumps(digests, indent=2) + "\n")
    project = "packages: " + " ".join("./" + name for name in packages) + "\n"
    project += "index-state: 2026-12-08T00:00:00Z\noptimization: False\n"
    for name in packages:
        project += f"\npackage {name}\n  ghc-options: -Wall -Werror\n"
    (root / "cabal.project").write_text(project)
    subprocess.run(["cabal", "build", "--offline", "--project-file=cabal.project",
                    "-j" + os.environ.get("BUILD_JOBS", "2"), "all"], cwd=root, check=True)
    raw = (root / "dist-newstyle/cache/plan.json").read_bytes()
    (out / f"{label}-plan.json").write_bytes(raw)
    units = json.loads(raw)["install-plan"]
    observed = {}
    for unit in units:
        name = unit["pkg-name"]
        assert name not in ("hekate", "mcp-fourteen", "mcp-client", "mcp-server", "mcp-protocol")
        local = unit.get("style") == "local" or unit.get("pkg-src", {}).get("type") == "local"
        if name.startswith("hekate-") or name == "triage" or local:
            assert local and name in packages and name not in observed, unit
            assert unit["pkg-version"] == ("0.2.0.14" if name == "triage" else "0.1.0.0")
            assert unit["component-name"] == ("exe:triage" if name == "triage" else "lib")
            observed[name] = str((root / unit["pkg-src"]["path"]).resolve(strict=True))
    assert observed == {name: str(root / name) for name in packages}, observed
    (out / f"{label}-roots.json").write_text(json.dumps(observed, indent=2) + "\n")
    print("Verified isolated plan", label, observed, flush=True)


if __name__ == "__main__":
    record, work, out = (Path(arg).resolve() for arg in sys.argv[1:4])
    for project in sys.argv[4:]:
        build(record, work, out, project)
