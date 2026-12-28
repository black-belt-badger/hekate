"""Read the pinned TLC dialect, including the runner's effective inputs."""
from functools import lru_cache
from hashlib import sha256
from pathlib import Path
import json
import re


HERE = Path(__file__).parent
TLA = Path("docs/developer/formal/tla")
ROWS = HERE.parent / "models.tsv"
CLAUSES = {
    "claimed ~> ~claimed": "Claimed",
    "sealed ~> Terminal": "Sealed",
    'owner = "leaving" ~> owner = "gone"': "Leaving",
    'worker = "returning" ~> Idle': "Returning",
    'owner = "gone" ~> settled # "open"': "FinishR",
}
PROGRESS = list(CLAUSES.values())[:4]
EXTRA = "remote bound seen outcome settled bad receipt".split()


@lru_cache
def predicates(clause):
    """Interpret the two TLA+ state predicates independently of Quint."""
    interaction = (TLA / "Interaction.tla").read_text()
    tests = {
        "claimed": lambda s: s.claimed,
        "~claimed": lambda s: not s.claimed,
        "sealed": lambda s: s.sealed,
        'owner = "leaving"': lambda s: s.owner == "leaving",
        'owner = "gone"': lambda s: s.owner == "gone",
        'worker = "returning"': lambda s: s.worker == "returning",
        'settled # "open"': lambda s: s.settled != "open",
    }
    for name in ("Idle", "Terminal"):
        (field, domain), = re.findall(rf"^{name} == (\w+) \\in (.+)$", interaction, re.M)
        tests[name] = lambda s, k=field, values=value(domain): getattr(s, k) in values
    trigger, response = clause.split(" ~> ")
    return tests[trigger], tests[response]


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


@lru_cache(maxsize=8192)
def value(text):
    # These finite domains have no escaped strings. Journal records use
    # (id, answer, retired) in the Quint projection.
    if text.startswith("{"):
        return sorted(json.loads("[" + text[1:-1] + "]"))
    text = re.sub(r'\[id \|-> (\d+),\s*answer \|-> ("[^"]+"),\s*retired \|-> (TRUE|FALSE)\]',
                  r'[\1,\2,\3]', text)
    return json.loads(text.replace("<<", "[").replace(">>", "]")
                      .replace("TRUE", "true").replace("FALSE", "false"))


def state(block):
    fields = {}
    for pair in block.strip().split("/\\ ")[1:]:
        key, val = pair.split(" = ", 1)
        assert key not in fields
        fields[key] = value(val.strip())
    assert fields
    return fields


def trace(log):
    path = []
    for number, action, block in re.findall(r"^State (\d+): <([^\n]+)>\n(.+?)\n\n", log, re.M | re.S):
        assert int(number) == len(path)+1
        path.append(dict(action=action.split(" line ")[0], state=state(block)))
    if "is violated by the initial state:" in log:
        assert not path
        block = log.split("is violated by the initial state:\n")[1].split("\n\n")[0]
        path.append(dict(action="Initial predicate", state=state(block)))
    return path


@lru_cache
def liveness(spec):
    interaction = (TLA / "Interaction.tla").read_text()
    reviewed = (TLA / "Reviewed.tla").read_text()
    source = reviewed if spec == "SpecR" else interaction
    wf, = re.findall(rf"^{spec} == .*WF_\w+\((\w+)\)$", source, re.M)
    group = interaction.split("Progress ==", 1)[1].split("\\*", 1)[0]
    clauses = [CLAUSES[c] for c in re.findall(r"\(([^()]+)\)", group)]
    assert clauses == PROGRESS
    if spec == "SpecR":
        finish, = re.findall(r"^FinishR == \((.+)\)$", reviewed, re.M)
        assert CLAUSES[finish] == "FinishR"
    return wf, clauses


def configuration(text):
    constants = {k: value(v) for k, v in re.findall(r'(\w+)\s*=\s*(\S+)', text)}
    spec, = re.findall(r"^SPECIFICATION (\w+)$", text, re.M)
    assert "CHECK_DEADLOCK FALSE" in text
    wf, clauses = (liveness(spec) if spec in ("Spec", "SpecR") and "Slots" in constants else (None, []))
    invariants, actions, temporal = [], [], []
    for kind, names in re.findall(r"^(INVARIANTS?|PROPERT(?:Y|IES)) (.+)$", text, re.M):
        for name in names.split():
            if kind.startswith("INV"):
                invariants.append(name)
            elif name == "Progress":
                temporal.extend(clauses)
            elif name == "FinishR":
                temporal.append(name)
            else:
                actions.append(name)
    assert bool(wf) == bool(temporal)
    return dict(spec=spec, constants=constants, invariants=invariants, actions=actions,
                temporal=temporal, fairness=wf)
