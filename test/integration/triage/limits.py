"""Exercise literal argv and revision-1 admission with the installed client."""
import os
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import subprocess as sp
import sys
import tempfile
from roundtrip import endpoint, NOV, JUL


def add(db, key, title, allowed=True):
    p = sp.run([os.environ["HEKATE_TRIAGE_BIN"], "peer", "add", db, key, title], capture_output=True, timeout=8)
    if allowed:
        assert p.returncode == 0, p.stderr
    else:
        assert p.returncode and b"initial row budget" in p.stderr


def literal(db, date, via, token, wrapper=False):
    add(db, "A", token)
    add(db, token, "Second")
    expected = dict(ticket="A", title=token, version=2, assignee=token, operation=token)
    second = dict(ticket=token, title="Second", version=1, assignee="", operation="")
    with endpoint(date, via, db, False, wrapper=wrapper) as cli:
        result, reviews = cli("claim", "A", token, token)
        assert result == dict(outcome="claimed", details=dict(row=expected))
        intent = dict(ticket="A", title=token, expected=1, worker=token, operation=token)
        assert reviews == [intent] * (2 if date == JUL else 1)
    saved = db.read_bytes()
    with endpoint(date, via, db, False, wrapper=wrapper) as cli:
        pair, prompts = cli("show", "A", token)
        assert not prompts and pair == dict(outcome="inspected", details=dict(rows=[expected, second]))
        for suffix, outcome in [(("1", token), "verified"), (("1", token+"!"), "unresolved"), ((), "assignment-found")]:
            result, prompts = cli("check", "A", token, token, *suffix)
            assert not prompts and result["outcome"] == outcome
            if outcome != "unresolved":
                assert result["details"]["row"] == expected and result["details"]["agreement"] == "unknown"
    assert db.read_bytes() == saved
    print(json.dumps(dict(date=date, via=via, case="wrapper" if wrapper else "direct", literal=token,
                          rows=[r["ticket"] for r in pair["details"]["rows"]], verified=True, unchanged=True)))


def size(row):
    return len(json.dumps(row, ensure_ascii=False, separators=(",", ":")).encode())


def initial(db, date, via, label):
    # Independent byte count, including UTF-8, quotes, short escapes and both empty fields.
    key = "x"*61438 if label.startswith("review-") else "T"
    title = 'Ł"\\\t'*3000
    row = dict(ticket=key, title=title, version=1, assignee="", operation="")
    if label.startswith("review-"):
        row["title"] = "y" * int(label.split("-")[1])
    else:
        row["title"] += "z" * (61440 - size(row) + int(label == "over"))
        assert size(row) == (61440 if label == "edge" else 61441)
    allowed = size(row) <= 61440
    add(db, key, row["title"], allowed)
    if allowed:
        with endpoint(date, via, db, False) as cli:
            result, reviews = cli("show", key)
            assert not reviews and result == dict(outcome="inspected", details=dict(row=row))
        with closing(sqlite3.connect(db)) as sql:
            assert sql.execute("SELECT * FROM jobs").fetchall() == [(key, row["title"], 1, None, None)]
    else:
        assert not db.exists()
        add(db, "saved", "Keep")
        before = db.read_bytes()
        add(db, key, row["title"], False)
        assert db.read_bytes() == before
    print(json.dumps(dict(date=date, via=via, case=label, rowBytes=size(row), imported=allowed, read=allowed)))


for day in (NOV, JUL):
    for transport in ("stdio", "http"):
        for symbol in ("+RTS", "-RTS", "--RTS", "+RTSx"):
            with tempfile.TemporaryDirectory() as work:
                literal(Path(work)/"db", day, transport, symbol)
        for test in ("edge", "over", "review-1", "review-3800", "review-3900", "review-4096"):
            with tempfile.TemporaryDirectory() as work:
                initial(Path(work)/"db", day, transport, test)
# The verifier runs this inside its extracted source distributions.
for symbol in ("+RTS", "-RTS", "--RTS"):
    with tempfile.TemporaryDirectory() as work:
        literal(Path(work)/"db", NOV, "stdio", symbol, wrapper=True)
