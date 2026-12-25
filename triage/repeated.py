"""Send distinct HTTP field lines to the packaged queue, including a live offer."""
from contextlib import closing
from http.client import HTTPConnection
from pathlib import Path
import json
import sqlite3
import subprocess as sp
import sys
import tempfile
from peer import JUL, PREFIX, encode

if not __debug__:
    sys.exit("Enable assertions")


def exercise(db, port):
    seq = 0

    def request(method, name, params, phase, expected):
        nonlocal seq
        source = "uri" if method == "resources/read" else "name"
        meta = {PREFIX+"protocolVersion": JUL, PREFIX+"clientCapabilities": {}}
        body = {source: name, "_meta": meta, **params}
        headers = [("MCP-Protocol-Version", JUL), ("Mcp-Method", method), ("Mcp-Name", name)]

        def post(fields, case, status, code):
            nonlocal seq
            seq += 1
            query = dict(jsonrpc="2.0", id=seq, method=method, params=body)
            payload = encode(query)
            with closing(HTTPConnection("127.0.0.1", port, timeout=6)) as c:
                c.putrequest("POST", "/mcp")
                c.putheader("Content-Type", "application/json")
                c.putheader("Content-Length", str(len(payload)))
                c.putheader("Accept", "application/json, text/event-stream")
                for key, value in fields:
                    c.putheader(key, value)
                c.endheaders(payload)
                r = c.getresponse()
                answer = json.loads(r.read())
            assert r.status == status and answer["jsonrpc"] == "2.0" and answer["id"] == seq
            assert ("result" in answer) == (code is None) and ("error" in answer) == (code is not None)
            assert answer.get("error", {}).get("code") == code
            if code == -32020:
                with closing(sqlite3.connect(db)) as sql:
                    assert sql.execute("SELECT version,assignee,operation FROM jobs").fetchall() == [(1, None, None)]
                    assert sql.execute("SELECT * FROM offers").fetchall() == offers
            print(json.dumps(dict(phase=phase, case=case, status=status, code=code)), flush=True)
            return answer.get("result")

        with closing(sqlite3.connect(db)) as sql:
            offers = sql.execute("SELECT * FROM offers").fetchall()
        assert len(offers) == int(phase == "finish")
        for (key, value), other in zip(headers, ("2025-11-25", "tools/list", "different"), strict=True):
            duplicate = [(key.swapcase(), other)]
            post(headers + duplicate, key+"-after", 400, -32020)
            post(duplicate + headers, key+"-before", 400, -32020)
            post(headers + [(key.swapcase(), value)], key+"-same", 400, -32020)
        return post(headers, "single", *expected)

    miss = (404, -32601)
    request("prompts/get", "draft", {}, "prompt", miss)
    request("resources/read", "file:///notes", {}, "resource", miss)
    row = request("tools/call", "queue.get", {"arguments": {"ticket": "A"}}, "read", (200, None))
    assert row["structuredContent"]["version"] == 1
    args = dict(target="A", subject="Plan", expected=1, worker="Ada", reference="op")
    offer = request("tools/call", "queue.claim", dict(arguments=args), "open", (200, None))
    assert offer["resultType"] == "input_required"
    final = request("tools/call", "queue.claim", dict(arguments=args, requestState=offer["requestState"]),
                    "finish", (200, None))
    assert final["structuredContent"] == dict(ticket="A", title="Plan", version=2, assignee="Ada", operation="op")
    with closing(sqlite3.connect(db)) as sql:
        assert sql.execute("SELECT version,assignee,operation FROM jobs").fetchall() == [(2, "Ada", "op")]
        assert not sql.execute("SELECT * FROM offers").fetchall()


with tempfile.TemporaryDirectory() as work:
    db = Path(work)/"cases.db"
    sp.run([sys.executable, "peer.py", "add", db, "A", "Plan"], check=True, timeout=6)
    with sp.Popen([sys.executable, "peer.py", "http", JUL, db], stdout=sp.PIPE) as peer:
        try:
            exercise(db, int(peer.stdout.readline()))
        finally:
            peer.terminate()
            peer.wait(timeout=6)
