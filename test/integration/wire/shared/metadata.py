"""Exercise identical request metadata on the quote service and the packaged queue."""
from contextlib import contextmanager, closing
from pathlib import Path
import json
import sqlite3
import subprocess as sp
import sys
import tempfile
from wire_helpers import NOV, JUL, hello, meta, rpc, read, send, post, stop, log

if not __debug__:
    raise SystemExit("Enable assertions")

LEVEL = "io.modelcontextprotocol/logLevel"
BAD = {"meta-null": None, "meta-array": [], "false": {"progressToken": False},
       "array": {"progressToken": []}, "object": {"progressToken": {}},
       "token-null": {"progressToken": None}}
GOOD = {"zero": {"progressToken": 0}, "fraction": {"progressToken": -0.5},
        "text": {"progressToken": ""}, "extension": {"org.example/note": {"x": False}},
        "info": {LEVEL: "info"}}
LEVEL_CASES = {"typo": {LEVEL: "typo"}, "level-array": {LEVEL: []}, "level-null": {LEVEL: None}}


@contextmanager
def connection(date, via, db=None):
    """Use a fresh peer with real pipes or HTTP. Verify every correlation and status."""
    july, http = date == JUL, via == "http"
    command = ([sys.executable, "peer.py", via, date, db] if db else
               [sys.argv[1], "http" if http else "server", "jul" if july else "nov"])
    with sp.Popen(command, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.PIPE, bufsize=0) as p:
        try:
            port = read(p) if http else None
            session = {}
            sequence = 0

            def request(method, params, fields, reject=False, *, mirror=..., failure=None, http_status=None):
                nonlocal sequence
                sequence += 1
                notify = method == "notifications/initialized"
                if not notify:
                    fields = {**meta, **fields} if july and isinstance(fields, dict) else fields
                    params = {**params, "_meta": fields}
                q = rpc(None if notify else sequence, method, params)
                if notify and params is None:
                    q.pop("params")
                if http:
                    headers = dict(session)
                    if method != "initialize":
                        headers["MCP-Protocol-Version"] = date
                    if july:
                        headers["Mcp-Method"] = method
                        if mirror is ... and method == "tools/call":
                            headers["Mcp-Name"] = params["name"]
                        elif mirror is not ... and mirror is not None:
                            headers["Mcp-Name"] = mirror
                        if method == "tools/call" and not db:
                            headers["Mcp-Param-Region"] = "north"
                    status, hs, response = post(port, q, headers)
                    expected = http_status if http_status is not None else (400 if reject else 202 if notify else 200)
                    assert status == expected, (method, status, expected)
                    if method == "initialize":
                        sid = hs.get("mcp-session-id")
                        assert bool(sid) == (not reject)
                        if sid:
                            session["Mcp-Session-Id"] = sid
                    if notify:
                        assert response is None
                        return
                else:
                    send(p, q)
                    if notify:
                        return
                    response = read(p)
                assert response["id"] == sequence and response["jsonrpc"] == "2.0"
                if reject or failure is not None:
                    assert "result" not in response and response["error"]["code"] == (-32602 if reject else failure)
                    return
                assert "error" not in response
                return response["result"]

            yield request
            if http:
                if db:
                    p.terminate()
                else:
                    stop(p)
            p.stdin.close()
            assert p.wait(timeout=6) == 0 or (http and db)
        finally:
            if p.poll() is None:
                p.kill()
                p.wait()


def exercise(date, via, db):
    july = date == JUL
    invalid = BAD | (LEVEL_CASES if july else {})
    valid = GOOD | ({} if july else LEVEL_CASES)
    begin, params = ("server/discover", {}) if july else ("initialize", hello["params"])
    if db and not july:
        # HTTP headers alone cannot establish that no hidden session was allocated.
        sys.path.insert(0, str(Path.cwd()))
        import peer
        assert Path(peer.__file__).resolve() == Path.cwd() / "peer.py"
        from peer import Peer, decode
        local = Peer(db, NOV, via == "http")
        with closing(local.db):
            for fields in invalid.values():
                q = rpc(1, begin, {**params, "_meta": fields})
                _, _, answer = local.handle(decode(json.dumps(q)), {})
                assert answer["error"]["code"] == -32602 and not local.sessions
    with connection(date, via, db) as request:
        for fields in invalid.values():
            request(begin, params, fields, reject=True)
        assert "capabilities" in request(begin, params, GOOD["zero"])
        if not july:
            request("notifications/initialized", {}, {})
        for label, fields in (invalid | valid).items():
            bad = label in invalid
            if db:
                with closing(sqlite3.connect(db, isolation_level=None)) as sql:
                    sql.execute("insert into jobs(ticket,title) values (?, 'Plan')", (label,))
                    def snapshot():
                        return (sql.execute("select * from jobs order by ticket").fetchall(),
                                sql.execute("select * from offers").fetchall())
                    args = dict(target=label, subject="Plan", expected=1, worker="Ada", reference="op-"+label)
                    call = dict(name="queue.claim", arguments=args)
                    before = snapshot()
                    if july:
                        if bad:
                            request("tools/call", call, fields, reject=True)
                            assert snapshot() == before
                        token = request("tools/call", call, {})["requestState"]
                        call["requestState"] = token
                        offered = snapshot()
                        assert offered[0] == before[0] and len(offered[1]) == 1 and offered[1][0][0] == token
                    if bad:
                        pending = snapshot()
                        request("tools/call", call, fields, reject=True)
                        assert snapshot() == pending
                    row = request("tools/call", call, GOOD["text"] if bad else fields)["structuredContent"]
                    assert row == dict(ticket=label, title="Plan", version=2, assignee="Ada", operation="op-"+label)
                    assert sql.execute("select * from jobs where ticket=?", (label,)).fetchone() == tuple(row[k] for k in
                        ("ticket", "title", "version", "assignee", "operation"))
                    assert not snapshot()[1]
            else:
                call = dict(name="shop.quote", arguments=dict(region="north", units=3))
                if bad:
                    request("tools/call", call, fields, reject=True)
                reply = request("tools/call", call, GOOD["text"] if bad else fields)
                assert reply["structuredContent"] == {"currency":"PLN", "cents":750}
            log(label, date=date, via=via, rejected=bad, recovered=bad, committed=bool(db))


if __name__ == "__main__":
    for date in (NOV, JUL):
        for via in ("stdio", "http"):
            with tempfile.TemporaryDirectory() as work:
                exercise(date, via, Path(work)/"queue.db" if sys.argv[1] == "--queue" else None)
