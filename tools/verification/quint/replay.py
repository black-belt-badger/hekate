"""Replay observed paths through the actual Quint successor and property operators."""
from .explore import encode, project


def replay(case, model, hidden, path, prop):
    key = case["id"]
    assert path and path[0]["action"] == "Init", key
    states = []
    for pos, entry in enumerate(path):
        observation = entry["state"]
        choices = model["Next"](states[-1]) if states else ((None, s) for s in model["Initial"])
        for label, candidate in choices:
            if encode(project(candidate, hidden)) != encode(observation):
                continue
            if pos and label != entry["action"]:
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


def publication(case, path, prop):
    key = case["id"]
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
