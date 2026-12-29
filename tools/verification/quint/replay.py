"""Replay observed paths through the actual Quint successor and property operators."""
from .explore import encode, project


def replay(case, model, hidden, path, prop):
    key = case["id"]
    if not path or path[0]["action"] != "Init":
        raise ValueError(f"{key} {prop} expected Init at step 0")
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
    if key == "intake/lost" and prop == "NoLateCancel":
        # Check the promised scenario independently of the exclusion predicate.
        if not (len(states) >= 2 and path[-1]["action"] == "Cancel"
                and states[-2].date == states[-1].date == "jul"
                and states[-2].job == "running" and states[-2].notice == "-"
                and states[-2].effect and states[-1].effect
                and states[-1].notice == "opaqueToken" and states[-1].job == "suppressed"):
            raise ValueError(f"{key} {prop} expected July opaque cancellation after effect "
                             f"and before commitment, observed {path[-2:]}")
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
