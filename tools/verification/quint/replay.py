"""Replay observed paths through the actual Quint successor and property operators."""
import json
from .explore import encode, project

FIXED = dict(phase="Review", owner="active", sealed=False, current=True, round=0,
             retry=0, jobs=["empty"], worker="idle", claimed=False, issued=[], result="None",
             cleanup="Pending", events=[], remote="A", bound="-", seen="-", bad=[])


def tlc_label(model, label, before, after):
    """TLC reports the outer disjunct and binds explicit action arguments."""
    if model == "Admission":
        return "NextA"
    if model == "Owner":
        if label == "Begin":
            return "NextO"
        return label if label in ("Interrupt", "Finish") else "Worker"
    if model == "Delivery" and label == "Stop":
        return "Stop(TRUE)" if after.closing else "Stop(FALSE)"
    if model == "Interaction" and label in ("Grant", "Start", "Discard"):
        slot, = [i for i, (x, y) in enumerate(zip(before.jobs, after.jobs, strict=True), 1) if x != y]
        return f"{label}({slot})"
    if model in ("Shutdown", "ShutdownSchedule", "Cleanup"):
        field = dict(Finish="release", Stop="stop", Dispose="dispose", Release="raw").get(label)
    else:
        field = dict(Intake={"Cancel": "notice"}, Receipt={"Read": "delivery"},
                     Response={"Open": "input", "Finish": "actual"}).get(model, {}).get(label)
    if field:
        item = getattr(after, field)
        return f"{label}({json.dumps(item[-1] if isinstance(item, tuple) else item)})"
    return label


def replay(case, model, hidden, path, tlc, prop=None):
    key = case["id"]
    assert path and path[0]["action"] == ("Initial predicate" if tlc else "Init"), key
    states = []
    for pos, entry in enumerate(path):
        observation = entry["state"].copy()
        if tlc and case["model"] == "Admission":
            for k, v in FIXED.items():
                assert observation.pop(k) == v, (key, k)
        if tlc and case["model"] == "Cleanup" and observation["ticket"] == []:
            observation["ticket"] = [False, "-"]
        choices = model["Next"](states[-1]) if states else ((None, s) for s in model["Initial"])
        for label, candidate in choices:
            if encode(project(candidate, hidden)) != encode(observation):
                continue
            if pos:
                actual = tlc_label(case["model"], label, states[-1], candidate) if tlc else label
                if actual != entry["action"]:
                    continue
            states.append(candidate)
            break
        else:
            raise AssertionError((key, "illegal step", pos, entry))
    if prop:
        last = states[-1]
        test = model[prop]
        if prop in case["obligations"]["actions"]:
            assert len(states) > 1 and last != states[-2] and not test(states[-2], last), (key, prop)
        elif test.__code__.co_argcount == 1:
            assert not test(last), (key, prop)
        else:
            assert not test(last, frozenset(t for _, t in model["Next"](last))), (key, prop)
    return states


def publication(case, path):
    key, prop = case["id"], case["property"]
    assert len(path) == 5, key
    first, second, dispose, publish = [step["action"].split("(")[0] for step in path[1:]]
    before, after = [step["state"] for step in path[-2:]]
    assert (dispose, publish) == ("Dispose", "Publish") and before["ticket"] == [], key
    assert (first, second) == (("Stop", "Finish") if before["overlapped"] else ("Finish", "Stop")), key
    assert after["ticket"] == [after[k] for k in ("release", "stop", "dispose")], key
    if prop == "ScheduleAbsent":
        assert key.split("/")[-1] == "-".join([str(before["overlapped"]).upper(), *after["ticket"]]), key
    elif prop == "NoOverlapDone":
        assert before["overlapped"] and after["ticket"] == ["failed"]*3, key
    else:
        assert prop == "StableCallbacks" and before["overlapped"], key
        assert {before["stop"], before["dispose"]} == {"ok", "failed"}, key
        assert after["ticket"] == [before["release"], before["dispose"], before["stop"]], key
    return dict(order=[first, second, dispose, publish], before=before, after=after)
