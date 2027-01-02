"""Check every local package and the transitive closure of both workspace plans."""
import json
from pathlib import Path
import sys

out = Path(sys.argv[1])
shared, client, server = ("hekate-" + name for name in ("shared", "client", "server"))
allowed = {shared: set(), client: {shared}, server: {shared}, "triage": {client, shared},
           "hekate-tests": {shared, client, server}}
old = {"hekate", "mcp-fourteen", "mcp-client", "mcp-server", "mcp-protocol"}


def check(edges, versions, wire):
    assert not old.intersection(edges)
    for name, expected in allowed.items():
        assert versions[name] == {"0.2.0.14" if name == "triage" else "0.1.0.0"}
        seen = set()
        todo = [name]
        while todo:
            for dep in edges[todo.pop()]:
                if dep not in seen:
                    todo.append(dep)
                    seen.add(dep)
        assert seen.intersection(allowed) == expected, (name, seen)
        if name != "hekate-tests":
            assert "hspec" not in seen
            if name == "triage":
                assert {"warp", "wai", "direct-sqlite", "http-client"} <= set(edges[name])
            else:
                assert not seen.intersection({"warp", "wai"})
            # aeson itself depends on QuickCheck. No local runtime uses it directly.
            assert "QuickCheck" not in edges[name]
        else:
            assert {"hspec", "QuickCheck"} <= set(edges[name])
            assert bool("warp" in seen) == wire


for wire in [True, False]:
    flag = "" if wire else "-"
    stack = json.loads((out / f"stack-{flag}wire-tests.json").read_text())
    check({p["name"]: p["dependencies"] for p in stack},
          {p["name"]: {p["version"]} for p in stack}, wire)
    plan = out / ("verification-plan.json" if wire else "default-plan.json")
    units = json.loads(plan.read_text())["install-plan"]
    names = {p["id"]: p["pkg-name"] for p in units}
    edges, versions = {}, {}
    for unit in units:
        name = unit["pkg-name"]
        versions.setdefault(name, set()).add(unit["pkg-version"])
        edges.setdefault(name, set()).update(names[i] for i in unit.get("depends", []))
    check(edges, versions, wire)
print("PASS Stack and Cabal dependency closures with and without wire-tests")
