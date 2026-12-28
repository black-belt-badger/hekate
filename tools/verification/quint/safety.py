"""Reviewed translations of the frozen TLC invariants and bracketed actions."""
from functools import lru_cache
from hashlib import sha256
import ast
import json
import re

from .oracle import HERE, TLA


@lru_cache
def references(line):
    if line.startswith("const "):
        return set()
    # Include loads in generators and local lambdas, not strings or field names.
    return {node.id[2:] for node in ast.walk(ast.parse(line))
            if isinstance(node, ast.Name) and isinstance(node.ctx, ast.Load) and node.id.startswith("q_")}


def closure(name, definitions):
    """The executable definition and every module binding used by it."""
    used = {}
    pending = {name}
    while pending:
        key = pending.pop()
        used[key] = definitions[key]
        pending.update((references(used[key]) & definitions.keys()) - used.keys())
    return used


def signature(used, constants):
    values = {k: constants[k] for k, line in used.items() if line.startswith("const ")}
    return sha256(json.dumps([used, values], sort_keys=True).encode()).hexdigest()


def executed(test, model):
    name = test.__name__.removeprefix("q_")
    return signature(closure(name, test.definitions), model)


@lru_cache
def translations():
    # The table is data. Never execute it or derive it from a candidate run.
    properties, definitions = {}, {}
    for row in (HERE/"safety.tsv").read_text().splitlines()[1:]:
        origin, kind, target, line = row.split("\t")
        module, name = target.split(".")
        bindings = definitions.setdefault(module, {})
        assert name not in bindings, target
        bindings[name] = line
        if kind != "helper":
            properties[target] = (origin, kind)
    return properties, definitions


@lru_cache
def declarations(module):
    text = (TLA/(module+".tla")).read_text()
    return {name: "action" if body.startswith("[][") else "invariant"
            for name, body in re.findall(r"^(\w+) ==\s*(.*)$", text, re.M)}


def verify(case, module, checks, model=None):
    properties, definitions = translations()
    constants = dict(case["obligations"]["constants"], Mutation=case["mutation"] or "")
    if model is not None and module == "Shutdown":
        shutdown(case, model)
    for kind in ("invariants", "actions"):
        for name in case["obligations"][kind]:
            key = f'{case["id"]} Quint {name}'
            # Resolve EXTENDS against the frozen module chain. Several names
            # (Once, CanFinish, Stable, ...) have unrelated meanings elsewhere.
            origin, = [m for m in case["modules"] if name in declarations(m)]
            assert declarations(origin)[name] == kind[:-1], key
            assert properties.get(module+"."+name) == (origin+"."+name, kind[:-1]), key
            expected = closure(name, definitions[module])
            digest = signature(expected, constants)
            if model is not None:
                test = model[name]
                assert getattr(test, "__name__", None) == "q_"+name and hasattr(test, "definitions"), key
                actual = closure(name, test.definitions)
                for dependency, line in expected.items():
                    assert actual.get(dependency) == line, f"{key} definition differs at {module}.{dependency}"
                assert actual == expected, f"{key} dependencies differ"
                assert signature(actual, model) == digest, f"{key} constants differ"
            assert checks[name].get("definition") == digest, f"{key} executed definition differs"


def shutdown(case, model):
    """Distinguish the Shutdown.tla clauses even off the reachable graph."""
    key = case["id"]
    initial, = model["Initial"]
    ready = initial._replace(release="ok", stop="failed", dispose="ok", overlapped=True)
    published = ready._replace(ticket=("ok", "failed", "ok"))
    inconsistent = published._replace(ticket=("failed", "failed", "ok"))
    order, record, finish = (model[name] for name in ("Order", "Record", "CanFinish"))
    assert order(initial) and order(ready), f"{key} Quint Order guard"
    assert not order(ready._replace(release="active")), f"{key} Quint Order release"
    assert not order(ready._replace(stop="-")), f"{key} Quint Order stop"
    assert record(initial) and record(published), f"{key} Quint Record guard"
    assert not record(inconsistent), f"{key} Quint Record ticket"
    unfinished = ready._replace(dispose="-", ticket=("ok", "failed", "-"))
    assert not record(unfinished), f"{key} Quint Record disposal"
    assert finish(ready, {published}) and finish(published, set()), f"{key} Quint CanFinish guard"
    assert not finish(ready, set()), f"{key} Quint CanFinish enabledness"
    if "StableCallbacks" in case["obligations"]["actions"]:
        stable = model["StableCallbacks"]
        assert stable(ready, published) and stable(published, published), f"{key} Quint StableCallbacks guard"
        # Each pair violates exactly one conjunct. Keep the ticket built from
        # the pre-state even when changing a single completed callback.
        for field, value in (("release", "failed"), ("stop", "ok"), ("dispose", "failed")):
            changed = published._replace(**{field: value})
            assert not stable(ready, changed), f"{key} Quint StableCallbacks {field}"
        assert not stable(published, published._replace(overlapped=False)), f"{key} Quint StableCallbacks frozen"
        assert not stable(ready, inconsistent), f"{key} Quint StableCallbacks publication"
