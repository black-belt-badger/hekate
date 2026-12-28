"""Fingerprint executed checks and exercise shutdown conditions outside reachable states."""
from functools import lru_cache
from hashlib import sha256
import ast
import json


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


def shutdown(case, model):
    """Distinguish the Shutdown clauses even off the reachable graph."""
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
