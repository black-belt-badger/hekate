"""Cross-process acceptance and counterexamples. Python 3.11+. Run via tools/verify-release."""
import json
import os
import subprocess as sp
import sys
import tempfile
from contextlib import contextmanager, closing
from pathlib import Path

from scenarios import JUL, NOV, connect

if not __debug__:
    sys.exit("Run with Python assertions enabled")
EXE = Path(sys.argv[1]).resolve()
OUTPUT = Path(sys.argv[2]).resolve()
OUTPUT.mkdir()
TITLE = "Sprawdź płatność – Łódź"
KEY, WHO, OP = "T-1", "Ada", "run-41"


def expect(result, label):
    assert result[-1] == {"cleanup": "Clean"}, result
    assert result[-2].get("outcome") == label, result
    return result[-2]["details"]


def reviews(result):
    return [e["round"] for e in result if "review" in e]


def take_review(proc, lines, index):
    while True:
        line = proc.stdout.readline()
        assert line, (lines, proc.stderr.read())
        event = json.loads(line)
        lines.append(event)
        if "review" in event:
            assert event["round"] == index and event["review"]["title"] == TITLE
            return


def approve(proc):
    proc.stdin.write("yes\n")
    proc.stdin.flush()


@contextmanager
def endpoint(tmp, date, binding, mode):
    db = tmp / "jobs.db"
    trace = tmp / "calls"
    env = {**os.environ, "TRIAGE_CASE": mode, "TRIAGE_TRACE": str(trace),
           "TRIAGE_PEER": str(Path(__file__).resolve().with_name("scenarios.py")), "PYTHONDONTWRITEBYTECODE": "1"}
    env.pop("TRIAGE_WORKER_MS", None)
    if mode == "interrupt":
        env["TRIAGE_WORKER_MS"] = "1400"
    peer = None
    address = str(db)
    if binding == "http":
        peer = sp.Popen([sys.executable, str(Path(__file__).resolve().with_name("scenarios.py")), "http", date, db],
                        text=True, stdout=sp.PIPE, env=env)
        address = peer.stdout.readline().strip()
        assert address.isdigit(), "loopback listener failed"

    def start(args):
        return sp.Popen([EXE, date, binding, address, *args], env=env,
                        stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.PIPE, text=True)

    try:
        yield start
    finally:
        if peer is not None:
            peer.terminate()
            peer.wait(timeout=5)
            peer.stdout.close()


def collect(proc, replies="", prior=None):
    raw, err = proc.communicate(replies, timeout=16)
    events = (prior or []) + [json.loads(line) for line in raw.splitlines()]
    assert len(events) >= 2, (raw, err)
    assert events[-1] == {"cleanup": "Clean"}, (events, err)
    success = events[-2]["outcome"] in ("claimed", "verified", "inspected")
    assert proc.returncode == (0 if success else 1), (proc.returncode, events, err)
    return events


def run(start, *args, replies=""):
    with start(args) as p:
        return collect(p, replies)


def wire(tmp):
    return [json.loads(line) for line in (tmp / "calls").read_text().splitlines()]


def job(db):
    return dict(db.execute("SELECT * FROM jobs WHERE ticket=?", (KEY,)).fetchone())


def check_competitors(date, binding, records, stored, calls):
    """Two clients with overlapping IDs must each follow the normal claim path."""
    single = json.loads((OUTPUT / f"{date}-{binding}-normal.json").read_text())["peer"]
    steps = single[:next(i for i, row in enumerate(single) if "committed" in row)]
    assert len(steps) == (14 if date == JUL else 10)
    # Each step is distinct within a client. At every prefix, a second
    # occurrence needs two predecessors. Both reviews precede each approval.
    counts = [0] * len(steps)
    commits = []
    for call in calls:
        if "committed" in call:
            assert counts[-1] >= 1
            commits.append(call["committed"])
            continue
        i = steps.index(call)
        counts[i] += 1
        assert counts[i] <= (counts[i-1] if i else 2), call
        if i == 7 or (i == 11 and date == JUL):
            assert counts[i-1] == 2
    assert counts == [2] * len(steps)
    assert commits == ([stored["operation"]] if stored["operation"] else [])
    for record, (worker, operation) in zip(records, [(WHO, OP), ("Bea", "run-42")], strict=True):
        for event in record:
            if "review" in event:
                assert (event["review"]["worker"], event["review"]["operation"]) == (worker, operation)
        if record[-2]["outcome"] == "claimed":
            assert (stored["assignee"], stored["operation"]) == (worker, operation)


def trial(date, binding, case):
    july = date == JUL
    pin = case in ("pinned", "changed-pinned")
    mode = {"changed-pinned": "different-initial", "stop-retry": "lookup-loss"}.get(case, case)
    records = []
    with tempfile.TemporaryDirectory() as work, closing(connect(Path(work) / "jobs.db")) as db:
        tmp = Path(work)
        db.execute("INSERT INTO jobs(ticket,title) VALUES(?,?)", (KEY, TITLE))
        with endpoint(tmp, date, binding, mode) as start:
            if case == "assigned-one":
                before = job(db)
                records = [run(start, "claim", KEY, WHO, OP, replies="yes\nyes\n"),
                           run(start, "check", KEY, WHO, OP)]
                for response in records:
                    reason = expect(response, "unresolved")["reason"]
                    assert reason.startswith("Domain") and "assignment before first revision" in reason
                    assert not reviews(response)
                calls = wire(tmp)
                assert [c["name"] for c in calls if c.get("name")] == ["queue.get", "queue.receipt"]
                assert [c["returned"] for c in calls if "returned" in c] == [
                    dict(before, version=1, operation=OP, assignee=WHO)] * 2
                assert job(db) == before
            elif case == "reuse-operation":
                db.execute("INSERT INTO jobs VALUES(?,?,?,?,?)", ("T-2", "Prior", 2, WHO, OP))
                attempted = run(start, "claim", KEY, WHO, OP, replies="yes\nyes\n")
                expect(attempted, "refused")
                previous = run(start, "check", KEY, WHO, OP)
                assert expect(previous, "unresolved")["reason"].startswith("Domain")
                assert not job(db)["operation"]
                assert db.execute("SELECT ticket FROM jobs WHERE operation=?", (OP,)).fetchone()[0] == "T-2"
                records = [attempted, previous]
            elif case == "overlap":
                db.execute("INSERT INTO jobs(ticket,title) VALUES('T-2','Second')")
                batch = run(start, "show", KEY, "T-2")
                rows = expect(batch, "inspected")["rows"]
                assert [r["ticket"] for r in rows] == [KEY, "T-2"]
                assert [e["execution"] for e in batch if "execution" in e] == ["Updated", "Updated"]
                assert [c["name"] for c in wire(tmp) if c.get("name")] == ["queue.get"] * 2
                records = [batch]
            elif case in ("race", "stale"):
                with start(["claim", KEY, WHO, OP]) as a, start(["claim", KEY, "Bea", "run-42"]) as b:
                    left, right = [], []
                    for i in range(2 if july else 1):
                        if i:
                            approve(a)
                            approve(b)
                        take_review(a, left, i)
                        take_review(b, right, i)
                    if case == "stale":
                        db.execute("UPDATE jobs SET title='Revised',version=version+1")
                    approve(a)
                    approve(b)
                    records = [collect(a, prior=left), collect(b, prior=right)]
                    outcomes = sorted(r[-2]["outcome"] for r in records)
                    if case == "stale":
                        assert outcomes == ["refused", "refused"] and not job(db)["operation"]
                    else:
                        assert outcomes == ["claimed", "refused"]
                        winner = next(r for r in records if r[-2]["outcome"] == "claimed")
                        assert expect(winner, "claimed")["row"] == job(db)
                    assert job(db)["version"] == 2
            else:
                answers = {"decline": "no\n", "eof": "", "stop-followup": "yes\nno\n",
                           "stop-retry": "yes\nyes\nno\n"}.get(case, "yes\nyes\nyes\n")
                row = run(start, "claim-pinned" if pin else "claim", KEY, WHO, OP, replies=answers)
                records.append(row)
                calls = wire(tmp)
                claim = [c for c in calls if c.get("name") == "queue.claim"]
                writes = [c for c in calls if c.get("committed")]
                assert [e["method"] for e in calls if "method" in e][:2] == (
                    ["server/discover", "tools/list"] if july else ["initialize", "notifications/initialized"])
                if binding == "http":
                    for c in calls:
                        if c.get("method") and c["method"] != "initialize":
                            assert c["hasSession"] == (not july) and c["wireVersion"] == date
                assert all(c["proof"] == pin for c in claim)
                assert all(e.get("review", {}).get("expected", 1) == 1 for e in row)
                for prompt in [e for e in row if "review" in e]:
                    assert prompt["description"] == "Claim the reviewed ticket"
                    assert prompt["tool"] == "queue.claim"
                    assert prompt["prepared"] == (["server/discover"] if july else []) + ["tools/list"] * 2
                if case == "normal":
                    assert [e["method"] for e in calls if "method" in e] == (
                        ["server/discover", "tools/list", "tools/list", "tools/call"]
                        + ["server/discover", "tools/list", "tools/list"]
                        + ["server/discover", "tools/list", "tools/list", "tools/call"]
                        + ["tools/list", "tools/list", "tools/call"] if july else
                        ["initialize", "notifications/initialized", "tools/list", "tools/list", "tools/call"]
                        + ["tools/list", "tools/list"] + ["tools/list", "tools/list", "tools/call"])
                    assert [e["cursor"] for e in calls if e.get("method") == "tools/list"] == (
                        [None, "actions"] * (4 if july else 3))
                expected_rounds = [0, 1] if july else [0]
                expected_calls = [False, True] if july else [False]
                if case in ("decline", "eof"):
                    assert expect(row, "declined")["evidence"] == "NotIssued"
                    expected_rounds, expected_calls = [0], []
                elif case == "stop-followup":
                    assert expect(row, "declined")["evidence"] == "Correlated"
                    expected_calls = [False]
                elif case in ("natural-version", "additional-fields"):
                    d = expect(row, "not-issued")
                    assert d["reason"] == "SchemaConflict" and d["evidence"] == "NotIssued"
                    if case == "natural-version":
                        assert (d["side"], d["path"], d["expected"], d["actual"]) == (
                            "InputSchema", ["properties", "expected", "maximum"], 2**53-1, None)
                    else:
                        assert (d["side"], d["path"], d["expected"], d["actual"]) == (
                            "OutputSchema", ["properties", "team"], None, {"type": "string"})
                    expected_rounds, expected_calls = [], []
                elif case == "drift":
                    assert expect(row, "check-receipt")["reason"] == "OfferChanged"
                    expected_calls = [False]
                elif case in ("different-initial", "wrong-policy") or case.startswith("initial-"):
                    if case.startswith("initial-"):
                        diff = {"initial-field": "/inputSchema/properties/worker/description",
                                "initial-output": "/outputSchema/properties/assignee/description",
                                "initial-title": "/title", "initial-annotation": "/annotations",
                                "initial-meta": "/_meta"}[case]
                        intent = dict(ticket=KEY, title=TITLE, operation=OP, worker=WHO, expected=1)
                        assert [(e["difference"], e["intent"]) for e in row if "blocked" in e] == [(diff, intent)], row
                        offers = [c["selected"] for c in calls if "selected" in c]
                        assert len(offers) == 2 and offers[0] == offers[1]
                    assert expect(row, "declined")["evidence"] == "NotIssued"
                    assert any("blocked" in e for e in row)
                    assert not db.execute("SELECT name FROM sqlite_master WHERE name='summary'").fetchone()
                    expected_rounds, expected_calls = [], []
                elif case in ("after-review", "metadata", "field", "whitespace", "duplicate", "disappear"):
                    reason = {"duplicate": "Ambiguous", "disappear": "MissingTool"}.get(case, "OfferChanged")
                    assert expect(row, "not-issued") == {"evidence": "NotIssued", "reason": reason}
                    expected_rounds, expected_calls = [0], []
                elif pin and (not july or case == "changed-pinned"):
                    assert expect(row, "not-issued")["reason"] == ("OfferChanged" if july else "UnsupportedAgreement")
                    expected_rounds, expected_calls = [], []
                elif case in ("lookup-loss", "stop-retry", "restore-drift"):
                    assert any(c.get("lost") == "lookup" for c in calls)
                    assert "PreflightFailed TransportLost" in [e.get("execution") for e in row]
                    if binding == "http":
                        expected_rounds = [0, 1, 1]
                        if case == "restore-drift":
                            assert expect(row, "check-receipt")["reason"] == "OfferChanged"
                            assert [c["scan"] for c in calls if "selected" in c] == [4]
                            expected_calls = [False]
                        elif case == "stop-retry":
                            expect(row, "declined")
                            expected_calls = [False]
                        else:
                            assert expect(row, "claimed")["row"] == job(db)
                    else:
                        assert expect(row, "check-receipt")["reason"] == "TransportLost"
                        expected_calls = [False]
                elif case == "expire":
                    assert expect(row, "check-receipt")["reason"] == "SessionExpired"
                    assert sum(c.get("method") == "initialize" for c in calls) == 2
                elif case in ("before", "loss", "interrupt", "wrong", "malformed"):
                    detail = expect(row, "check-receipt")
                    assert detail["evidence"] == ("Correlated" if case in ("wrong", "malformed") else "PossiblyIssued")
                    reason = {"before": "TransportLost", "loss": "TransportLost", "interrupt": "Interrupted",
                              "wrong": "Domain", "malformed": "OutputFailure"}[case]
                    assert detail["reason"].startswith(reason), detail
                    if case == "interrupt" and binding == "stdio":
                        assert [c["cancel"] for c in calls if c.get("cancel")] == [claim[-1]["id"]]
                else:
                    assert expect(row, "claimed")["row"] == job(db)
                if case.startswith("approved-"):
                    offers = [c["selected"] for c in calls if "selected" in c]
                    assert len(offers) == (4 if july else 3) and all(t == offers[0] for t in offers)
                    if case == "approved-field":
                        shown = [["worker", "Name of the assignee"]]
                        assert [e["fieldDescriptions"] for e in row if "review" in e] == [shown] * len(expected_rounds)
                    else:
                        assert offers[0]["annotations"] == {}
                assert [c["follow"] for c in claim] == expected_calls, calls
                assert reviews(row) == expected_rounds, row
                committed = row[-2]["outcome"] == "claimed" or case in ("loss", "interrupt", "wrong", "malformed")
                assert len(writes) == int(committed) and job(db)["operation"] == (OP if committed else None)
                assert job(db)["version"] == 1 + int(committed)

        # The old peer and worker have ended. Reopen the store with a fresh process.
        if case in ("normal", "before", "loss", "interrupt", "wrong", "malformed"):
            offset = len(wire(tmp))
            with endpoint(tmp, date, binding, "normal") as fresh:
                answer = run(fresh, "check", KEY, WHO, OP, "1", TITLE)
                if case == "before":
                    expect(answer, "unresolved")
                else:
                    assert expect(answer, "verified")["row"] == job(db)
                records.append(answer)
                if case == "normal":
                    wrong = run(fresh, "check", KEY, "Bea", OP)
                    assert expect(wrong, "unresolved")["reason"].startswith("Domain")
                    repeated = run(fresh, "claim", KEY, WHO, OP)
                    assert expect(repeated, "assignment-found")["checked"] == "identity-only"
                    assert not reviews(repeated)
                    records.extend([wrong, repeated])
            assert not any(c.get("name") == "queue.claim" for c in wire(tmp)[offset:])
        if case == "normal":
            # Reverse both protocol and transport on the same durable record.
            other_date = NOV if july else JUL
            other_via = "http" if binding == "stdio" else "stdio"
            with endpoint(tmp, other_date, other_via, "normal") as other:
                readback = run(other, "show", KEY)
                assert expect(readback, "inspected")["row"] == job(db)
                records.append(readback)
        calls = wire(tmp)
        assert sum("committed" in c for c in calls) == int(bool(job(db)["operation"]))
        if case in ("race", "stale"):
            check_competitors(date, binding, records, job(db), calls)
        key = f"{date}-{binding}-{case}"
        report = {"date": date, "transport": binding, "case": case,
                  "outcomes": [r[-2]["outcome"] for r in records],
                  "reviews": [reviews(r) for r in records], "version": job(db)["version"],
                  "commits": sum("committed" in c for c in calls),
                  "summaryEntries": (db.execute("SELECT count(*) FROM summary").fetchone()[0]
                                     if db.execute("SELECT name FROM sqlite_master WHERE name='summary'").fetchone() else 0),
                  "wire": sum("method" in c for c in calls)}
        (OUTPUT / (key + ".json")).write_text(json.dumps(
            {**report, "clients": records, "peer": calls, "stored": job(db)}, indent=2) + "\n")
        print(json.dumps(report), flush=True)


for date in (NOV, JUL):
    for transport in ("stdio", "http"):
        cases = ["reuse-operation", "overlap", "before", "normal", "decline", "eof", "race", "stale", "loss", "interrupt", "wrong",
                 "after-review", "metadata", "field", "whitespace", "duplicate", "disappear", "reorder",
                 "malformed", "natural-version", "additional-fields", "different-initial", "pinned",
                 "initial-field", "initial-title", "initial-meta", "initial-output", "initial-annotation",
                 "approved-field", "approved-annotation", "assigned-one"]
        if date == JUL:
            cases += ["wrong-policy", "stop-followup", "drift", "lookup-loss", "changed-pinned"]
            if transport == "http":
                cases.extend(["stop-retry", "restore-drift"])
        elif transport == "http":
            cases.append("expire")
        for case in cases:
            trial(date, transport, case)
