"""Finite-state backend for Quint models with explicit labelled successor sets."""
from collections import deque
from hashlib import sha256
import json

from .safety import executed


def project(state, hidden=()):
    def data(x):
        if isinstance(x, frozenset):
            return sorted(x)
        if isinstance(x, tuple):
            return [data(v) for v in x]
        return x
    return {k: data(v) for k, v in state._asdict().items() if k not in hidden}


def encode(x):
    return json.dumps(x, separators=(",", ":"), sort_keys=True)


def signature(states, initial, edges):
    """Canonical adjacency including initial membership. Never hash to decide membership."""
    ids = [sha256(encode(s).encode()).hexdigest() for s in states]
    assert len(set(ids)) == len(ids)
    rows = []
    for i, successors in enumerate(edges):
        targets = sorted({(name, ids[j]) for name, j in successors})
        rows.append(sha256(encode([ids[i], i in initial, targets]).encode()).digest())
    return sha256(b"".join(sorted(rows))).hexdigest()


def components(edges, reachable):
    """Kosaraju on the response-free suffix, with no recursion depth limit."""
    seen, order, incoming = set(), [], {}
    for start in reachable:
        if start in seen:
            continue
        stack = [start]
        while stack:
            i = stack.pop()
            if i < 0:
                order.append(~i)
            elif i not in seen:
                seen.add(i)
                stack.append(~i)
                for _, j in edges[i]:
                    if j in reachable:
                        incoming.setdefault(j, []).append(i)
                        if j not in seen:
                            stack.append(j)
    group = {}
    for start in reversed(order):
        stack = [start]
        while stack:
            i = stack.pop()
            if i not in group:
                group[i] = start
                stack.extend(incoming.get(i, ()))
    return group


class Graph:
    def __init__(self, model, invariants, actions, hidden=()):
        self.model = model
        self.hidden = hidden
        self.states, self.edges, self.parent = [], [], []
        self.initial, self.advance = set(), []
        indices = {}
        self.failed = {}
        self.checks = {}
        inv = {k: model[k] for k in invariants}
        act = {k: model[k] for k in actions}
        for label, test in (inv | act).items():
            self.checks[label] = dict(tested=0, definition=executed(test, model))
        self.action_count = 0

        def add(s, pred):
            if s not in indices:
                indices[s] = len(indices)
                self.states.append(s)
                self.parent.append(pred)
            return indices[s]

        for s in sorted(model["Initial"], key=lambda s: encode(project(s))):
            self.initial.add(add(s, None))
        assert self.initial
        # The list grows until every newly discovered state has been expanded.
        for i, s in enumerate(self.states):
            if hidden:
                assert all(getattr(s, k) == getattr(self.states[0], k) for k in hidden)
            choices = model["Next"](s)
            targets = frozenset(t for _, t in choices)
            outgoing = [(label, add(t, (i, label))) for label, t in sorted(
                choices, key=lambda pair: (pair[0], repr(pair[1])))]
            self.edges.append(outgoing)
            if "Fair" in model:
                fair = model[model["Fair"]](s)
                assert fair <= choices
                self.advance.append({indices[t] for _, t in fair if s != t})
            for name, test in inv.items():
                ok = test(s) if test.__code__.co_argcount == 1 else test(s, targets)
                self.checks[name]["tested"] += 1
                if not ok:
                    self.failed.setdefault(name, (i, None))
            for label, j in outgoing:
                # [][P]_vars admits every stuttering step, even a named one.
                if i == j:
                    continue
                self.action_count += 1
                for name, test in act.items():
                    self.checks[name]["tested"] += 1
                    if not test(s, self.states[j]):
                        self.failed.setdefault(name, (i, (label, j)))
        for name, check in self.checks.items():
            assert check["tested"] > 0, name
            check["result"] = "violated" if name in self.failed else "holds"
            if name in self.failed:
                check["trace"] = self.trace(*self.failed[name])
        self.summary = dict(initial=len(self.initial), states=len(indices),
                            edges=sum(map(len, self.edges)), nonstuttering=self.action_count,
                            quiescent=self.edges.count([]), pending=len(indices)-len(self.edges))

    def trace(self, i, last=None):
        path = [] if last is None else [last]
        while self.parent[i] is not None:
            parent, name = self.parent[i]
            path.append((name, i))
            i = parent
        path.append(("Init", i))
        return [dict(action=name, state=project(self.states[k], self.hidden))
                for name, k in reversed(path)]

    def progress(self, name, fairness=True, expected=None):
        # A bad suffix starts at p and never visits q. In a finite graph with
        # stuttering and one WF(A) it has a fair continuation iff it reaches
        # a disabled state or an SCC with an internal non-stuttering A edge.
        monitor = self.model[name]
        truth = [monitor(s) for s in self.states]
        if expected is not None:
            trigger, response = expected
            for i, (p, q) in enumerate(truth):
                assert p is trigger(self.states[i]), f"{name} trigger differs at state {i}"
                assert q is response(self.states[i]), f"{name} response differs at state {i}"
        starts = [i for i, (p, q) in enumerate(truth) if p and not q]
        assert starts, f"unobserved {name}"
        reachable = set(starts)
        pending = deque(starts)
        while pending:
            for _, j in self.edges[pending.popleft()]:
                if not truth[j][1] and j not in reachable:
                    reachable.add(j)
                    pending.append(j)
        group = components(self.edges, reachable)
        disabled = sum(not self.advance[i] for i in reachable)
        internal = sum(group[i] == group.get(j) for i in reachable for j in self.advance[i])
        result = "holds" if fairness and not (disabled or internal) else "violated"
        report = dict(result=result, tested=len(truth), triggers=len(starts), suffix=len(reachable),
                      disabled=disabled, internalAdvance=internal)
        if expected is not None:
            report.update(predicateStates=len(truth), antecedents=sum(p for p, q in truth),
                          responses=sum(q for p, q in truth))
        if not fairness:
            i = starts[0]
            assert self.advance[i] and truth[i] == (True, False)
            report.update(prefix=self.trace(i), cycle=["Stutter"], enabled=True, occurs=False)
        else:
            self.checks[name] = report
        return report
