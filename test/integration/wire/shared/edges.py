"""Exercise identical November readiness and July HTTP ordering on both services."""
import os
import base64
from contextlib import closing
from pathlib import Path
import sqlite3
import subprocess as sp
import sys
import tempfile
from metadata import connection, NOV, JUL, hello, log

queue = sys.argv[1] == "--queue"
valid = {"omitted": None, "empty": {}, "extension": {"_meta": {"org.example/a": []}},
         "opaque": {"_meta": {"progressToken": False}}}
invalid = {"array": [], "null": {"_meta": None}, "list": {"_meta": []}, "bool": {"_meta": False},
           "text": {"_meta": "a"}, "number": {"_meta": 1}, "withheld": None}


def readiness(via, case, db):
    notify = "notifications/initialized"
    args = (dict(name="queue.claim", arguments=dict(target="A", subject="Plan", expected=1,
                                                     worker="Ada", reference="review")) if queue else
            dict(name="shop.quote", arguments=dict(region="north", units=3)))

    def check_store(assigned):
        if db:
            with closing(sqlite3.connect(db)) as sql:
                assert sql.execute("SELECT * FROM jobs").fetchall() == [
                    ("A", "Plan", 2, "Ada", "review") if assigned else ("A", "Plan", 1, None, None)]
                assert not sql.execute("SELECT * FROM offers").fetchall()

    with connection(NOV, via, db) as request:
        assert request("initialize", hello["params"], {})["protocolVersion"] == NOV
        if case in invalid:
            if case != "withheld":
                request(notify, invalid[case], {}, http_status=400)
            for method, params in (("tools/list", {}), ("tools/call", args)):
                request(method, params, {}, failure=-32600, http_status=200 if queue else 409)
            check_store(False)
            request(notify, {}, {})
        else:
            request(notify, valid[case], {})
        assert request("tools/list", {}, {})["tools"]
        row = request("tools/call", args, {})["structuredContent"]
        assert row == (dict(ticket="A", title="Plan", version=2, assignee="Ada", operation="review")
                       if queue else dict(currency="PLN", cents=750))
        check_store(True)
        log(case, date=NOV, via=via, rejected=case in invalid, recovered=case in invalid, final=row)


def headers(db):
    tool = "queue.get" if queue else "shop.quote"
    with connection(JUL, "http", db) as request:
        for method, source, value in (("tools/call", "name", tool), ("resources/read", "uri", "file:///notes"),
                                      ("prompts/get", "name", "draft")):
            encoded = "=?base64?" + base64.b64encode(value.encode()).decode() + "?="
            for case, mirror, body in (("plain", value, value), ("encoded", encoded, value),
                    ("wrong", "wrong", value), ("missing", None, value), ("absent", None, ...),
                    ("null", None, None), ("number", value, 7), ("bad64", "=?base64?%%?=", value)):
                params = {} if body is ... else {source: body}
                if method == "tools/call":
                    params["arguments"] = dict(ticket="A") if queue else dict(region="north", units=3)
                matched = case in ("plain", "encoded")
                status, code = ((200, None) if method == "tools/call" else (404, -32601)) if matched else (400, -32020)
                result = request(method, params, {}, mirror=mirror, failure=code, http_status=status)
                if code is None:
                    assert result["structuredContent"] == (dict(ticket="A", title="Plan", version=1, assignee="", operation="")
                                                           if queue else dict(currency="PLN", cents=750))
                log(method + "/" + case, date=JUL, via="http", status=status, code=code)


def seed(folder):
    if queue:
        db = Path(folder) / "queue.db"
        sp.run([os.environ["HEKATE_TRIAGE_BIN"], "peer", "add", db, "A", "Plan"], check=True, timeout=6)
        return db
    return None


for binding in ("stdio", "http"):
    for label in valid | invalid:
        with tempfile.TemporaryDirectory() as work:
            readiness(binding, label, seed(work))
with tempfile.TemporaryDirectory() as work:
    headers(seed(work))
