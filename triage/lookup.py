"""A compact JSON writer and a separate installed CLI share only the database."""
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import subprocess as sp
import sys
import tempfile
from peer import JUL, NOV, connect
from roundtrip import endpoint

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "checks"))
from metadata import connection, hello, log

if not __debug__:
    sys.exit("Enable assertions")

# Four prefix bytes, two quotes and 10,239 six-byte escapes give 61,440.
EDGE = "edge" + "\b\f"*5119 + "\b"
BIG = "T" + "\b"*12000
OP = "o" + "\f"*12000
TAB = "\t"*12000
CASES = {
    # ticket, operation, expected ticket import, expected direct assignment
    "both": (BIG, OP, False, False),
    "ticket": (BIG, "op", False, False),
    "backspace": ("T", BIG, True, False),
    "form-feed": ("T", OP, True, False),
    "ticket-edge": (EDGE, "op", True, True),
    "ticket-over": (EDGE+"x", "op", False, False),
    "op-edge": ("T", EDGE, True, True),
    "op-over": ("T", EDGE+"x", True, False),
    "tabs": ("T"+TAB, "o"+TAB, True, True),
    "short": ("T\f", "o\b", True, True),
    "ascii": ("T", "r"*60900, True, True),
    "quotes": ("T", '"'*30000, True, True),
    "utf8": ("T", "𝒜"*15000, True, True),
    "separator": ("T", "q"+"\u2028"*11000, True, True),
}


def exercise(date, via, label, db):
    ticket, op, imported, accepted = CASES[label]
    title = "Plan"
    if label.startswith("joint"):
        title = "0123456789abcdef" + ("x" if label == "joint-row" else "")
        def width(value):
            return len(json.dumps(value, separators=(",", ":")).encode())
        successor = dict(ticket=ticket, title=title, version=2, assignee="Ada", operation=op)
        assert width(successor) == 61440 + int(label == "joint-row")
        assert width(ticket) + 4*(ticket.count("\b")+ticket.count("\f")) == 61440
        assert width(op) + 4*(op.count("\b")+op.count("\f")) == 61440 + 4*int(label == "joint-key")
    add = sp.run([sys.executable, "peer.py", "add", db, ticket, title], capture_output=True, timeout=6)
    assert (add.returncode == 0) == imported
    if not imported:
        assert b"lookup budget" in add.stderr and not db.exists()
    with closing(connect(db)) as sql:
        sql.row_factory = None
        if not imported:
            # Simulate a ticket left by an older importer. New writers must still check it.
            sql.execute("insert into jobs(ticket,title) values (?, ?)", (ticket, title))
        def state():
            return (sql.execute("select * from jobs").fetchall(), sql.execute("select * from offers").fetchall())
        initial = ([(ticket, title, 1, None, None)], [])
        assert state() == initial
        identity = [ticket, "Ada", op]
        if not accepted:
            with endpoint(date, via, db, False) as cli:
                decision, prompts = cli("claim", *identity)
            assert not prompts and state() == initial
            assert decision["outcome"] in ("not-issued", "unresolved")
            if decision["outcome"] == "unresolved":
                assert decision["details"]["reason"] == "Budget"
            else:
                assert decision["details"]["evidence"] == "NotIssued"

        args = dict(target=ticket, subject=title, expected=1, worker="Ada", reference=op)
        call = dict(name="queue.claim", arguments=args)
        reads = []
        with connection(date, via, db) as request:
            if date == NOV:
                request("initialize", hello["params"], {})
                request("notifications/initialized", {}, {})
            else:
                request("server/discover", {}, {})
            result = request("tools/call", call, {})
            if not accepted:
                assert result["isError"] and state() == initial
                assert "cannot be recovered" in result["content"][0]["text"]
                if date == JUL:
                    # An unexpired stored offer must also survive the refusal unchanged.
                    sql.execute("insert into offers values ('old', ?, 4102444800)", (json.dumps(args, sort_keys=True),))
                    pending = state()
                    result = request("tools/call", dict(call, requestState="old"), {})
                    assert result["isError"] and state() == pending
                    assert "cannot be recovered" in result["content"][0]["text"]
            else:
                if date == JUL:
                    assert len(state()[1]) == 1
                    result = request("tools/call", dict(call, requestState=result["requestState"]), {})
                row = dict(ticket=ticket, title=title, version=2, assignee="Ada", operation=op)
                assert result["structuredContent"] == row
                assert state() == ([(ticket, title, 2, "Ada", op)], [])
        if accepted:
            saved = state()
            opposite = (JUL if date == NOV else NOV, "stdio" if via == "http" else "http")
            for when, how in [(date, via), opposite]:
                with endpoint(when, how, db, False) as cli:
                    for command, outcome in [(("show",ticket),"inspected"),
                                             (("check",*identity),"assignment-found"),
                                             (("check",*identity,"1",title),"verified")]:
                        observed, prompts = cli(*command)
                        assert not prompts and observed["outcome"] == outcome and observed["details"]["row"] == row
                        reads.append(outcome)
                assert state() == saved
        log(label, date=date, via=via, imported=imported, committed=accepted,
            legacyOfferRetained=not accepted and date == JUL, reads=reads)


if sys.argv[2:] == ["--joint"]:
    # Each compact key is 30,680 bytes. 7,690 short escapes charge another 30,760.
    ticket = "t"*15298 + "\b\f"*3845
    op = "o"*15298 + "\f\b"*3845
    CASES = {"joint": (ticket, op, True, True),
             "joint-row": (ticket, op, True, False),
             "joint-key": (ticket, op[2:]+"\b", True, False)}


for profile in (NOV, JUL):
    for transport in ("stdio", "http"):
        for case in CASES:
            with tempfile.TemporaryDirectory() as work:
                if case == "tabs":
                    stock = Path(work)/"stock.db"
                    key, reference = CASES[case][:2]
                    sp.run([sys.executable, "peer.py", "add", stock, key, "Plan"], check=True)
                    with endpoint(profile, transport, stock, False) as cli:
                        decision, prompts = cli("claim", key, "Ada", reference)
                    assert decision["outcome"] == "claimed" and len(prompts) == (2 if profile == JUL else 1)
                    with closing(sqlite3.connect(stock)) as sql:
                        assert sql.execute("select * from jobs").fetchall() == [(key, "Plan", 2, "Ada", reference)]
                exercise(profile, transport, case, Path(work)/"queue.db")
