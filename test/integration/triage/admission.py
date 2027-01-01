"""Exercise the actual queue service, checking durable state after each message."""
import os
import json
import select
import sqlite3
import subprocess as sp
import sys
import tempfile
from contextlib import closing
from http.client import HTTPConnection
from pathlib import Path
from scenarios import JUL, NOV, PREFIX, INFO, LIMIT, Peer

if not __debug__:
    sys.exit("Enable assertions")


def run(date, via, db):
    july, http = date == JUL, via == "http"
    caps = PREFIX + "clientCapabilities"
    hello = dict(protocolVersion=NOV, capabilities={}, clientInfo=dict(name="control", version="1"))
    invalid = {"null": None, "boolean": False, "fraction": 1.5, "array": [], "object": {}}
    mixed = {"result": {}, "error": {"code": -32602, "message": "unexpected"}}

    def report(case, **facts):
        print(json.dumps(dict(date=date, via=via, case=case, **facts)), flush=True)

    def message(ident, method, **params):
        if july:
            params["_meta"] = {PREFIX+"protocolVersion": JUL, caps: {}}
        return dict(jsonrpc="2.0", method=method, id=ident, params=params)

    # A missing session header alone cannot rule out a hidden pairing.
    if not july:
        local = Peer(db, NOV, http)
        try:
            for label, value in {**invalid, **mixed}.items():
                q = message(label, "initialize", **hello)
                q[label if label in mixed else "id"] = value
                assert local.handle(q, {})[2]["error"]["code"] == -32600 and not local.sessions
        finally:
            local.db.close()

    with sp.Popen([os.environ["HEKATE_TRIAGE_BIN"], "peer", via, date, db], stdin=sp.PIPE, stdout=sp.PIPE, bufsize=0) as p:
        def receive():
            assert select.select([p.stdout], [], [], 6)[0]
            return json.loads(p.stdout.readline())

        def send(q, status=200):
            # Preserve the numeric lexeme through transport.
            raw = json.dumps(q).encode().replace(b'"@revision@"', revision.encode())
            if not http:
                p.stdin.write(raw+b"\n")
                return receive() if "id" in q else None
            headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream", **session}
            if q["method"] != "initialize":
                headers["MCP-Protocol-Version"] = date
            if july:
                headers["Mcp-Method"] = q["method"]
                if q["method"] == "tools/call":
                    headers["Mcp-Name"] = q["params"]["name"]
            c = HTTPConnection("127.0.0.1", port, timeout=6)
            try:
                c.request("POST", "/mcp", raw, headers)
                r = c.getresponse()
                assert r.status == status, (q["method"], r.status, status)
                if q["method"] == "initialize":
                    sid = r.getheader("Mcp-Session-Id")
                    assert bool(sid) == (status == 200)
                    if sid:
                        session["Mcp-Session-Id"] = sid
                data = r.read()
                return json.loads(data) if data else None
            finally:
                c.close()

        try:
            session, revision = {}, "1"
            port = receive() if http else None
            method = "server/discover" if july else "initialize"
            params = {} if july else hello
            for label, value in {**invalid, **mixed}.items():
                q = message("begin-"+label, method, **params)
                q[label if label in mixed else "id"] = value
                answer = send(q, 400)
                assert answer["error"]["code"] == -32600 and "result" not in answer
                assert ("id" in answer) == (label in mixed) and not session
                report("begin-"+label, code=-32600)
            assert "result" in send(message("begin", method, **params))
            if not july:
                ready = message(None, "notifications/initialized")
                del ready["id"]
                assert send(ready, 202) is None

            bad = {k: -32600 for k in (*invalid, *mixed)}
            invalid_revisions = ("rounded", "fractional", "bool-revision", "too-high", "negative")
            bad.update({k: -32602 for k in ("responses", "long-id")})
            bad.update({"sampling": -32602, "nested": -32602} if july else {"task": -32601})
            numbers = {"rounded": "1.00000000000000000001", "fractional": "1.5", "bool-revision": "true",
                       "too-high": "9007199254740992.0", "negative": "-1.0", "decimal": "1.0",
                       "exponent": "10e-1", "last": "9007199254740990.0", "limit": "9007199254740991e0"}
            with closing(sqlite3.connect(db, isolation_level=None)) as sql:
                def state():
                    return list(sql.execute("select * from jobs order by ticket")), list(sql.execute("select * from offers"))
                def expect_refusal(q, reason):
                    before = state()
                    reply = send(q)
                    assert set(reply) == {"jsonrpc", "id", "result"} and reply["id"] == q["id"]
                    expected = {"isError": True, "content": [{"type": "text", "text": reason}]}
                    if july:
                        expected.update(resultType="complete", _meta={PREFIX+"serverInfo": INFO})
                    assert reply["result"] == expected and state() == before

                revision_reason = f"expected must be an integer from 1 to {LIMIT}"
                sample = dict(target="T", subject="Plan", expected=1, worker="Ada", reference="op")
                for label, params, reason in [
                    ("revision-zero", {"name":"queue.claim","arguments":dict(sample,expected=0)}, revision_reason),
                    ("revision-string", {"name":"queue.claim","arguments":dict(sample,expected="one")}, revision_reason),
                    ("blank-ticket", {"name":"queue.get","arguments":{"ticket":" "}}, "ticket must be a nonblank string"),
                    ("omitted-args", {"name":"queue.receipt"}, "Expected fields: operation"),
                    ("extra-field", {"name":"queue.receipt","arguments":{"operation":"op","extra":1}}, "Expected fields: operation"),
                ]:
                    expect_refusal(message(label, "tools/call", **params), reason)
                    report(label, refusal=reason)
                for label, name, args, status in [("unknown-tool","queue.other",{},200),
                                                  ("invalid-envelope","queue.get",None,400)]:
                    before = state()
                    reply = send(message(label, "tools/call", name=name, arguments=args), status)
                    assert reply["id"] == label and reply["error"]["code"] == -32602
                    assert "result" not in reply and state() == before
                    report(label, code=-32602)
                for label in [*bad, *invalid_revisions, "zero", "empty", "max-id", "decimal", "exponent", "last", "limit", "oversize", "nul"]:
                    title = "A\0B" if label == "nul" else "Plan"
                    n = {"last": 2**53-2, "limit": 2**53-1}.get(label, 1)
                    sql.execute("insert into jobs(ticket,title,version) values (?,?,?)", (label,title,n))
                    args = dict(target=label, subject=title, expected="@revision@", worker="Ada",
                                reference=("x"*61440 if label=="oversize" else "op-"+label))
                    basic = dict(name="queue.claim", arguments=args)
                    revision = numbers.get(label, "1")
                    before = state()
                    if label in ("oversize", "nul", "limit"):
                        result = send(message(label, "tools/call", **basic))["result"]
                        assert result["isError"] and state() == before
                        report(label, refused=True)
                        continue
                    if july:
                        # Invalid opening requests must not create even a temporary offer.
                        if label in invalid_revisions:
                            expect_refusal(message("open-"+label, "tools/call", **basic), revision_reason)
                        if label in bad:
                            initial = message("open-bad-"+label, "tools/call", **basic)
                            alter(initial, label, invalid, mixed, caps)
                            assert send(initial, 400)["error"]["code"] == bad[label] and state() == before
                        revision = str(n) if label not in ("exponent", "decimal") else revision
                        token = send(message("open-"+label, "tools/call", **basic))["result"]["requestState"]
                        basic["requestState"] = token
                        assert len(state()[1]) == 1
                        revision = numbers.get(label, "1") if label in bad or label in invalid_revisions or label=="last" else str(n)
                    q = message({"zero":0, "empty":"", "max-id":"r"*2046}.get(label, label), "tools/call", **basic)
                    if label in invalid_revisions:
                        expect_refusal(q, revision_reason)
                        revision = "1"
                        q = message("valid-"+label, "tools/call", **basic)
                    if label in bad:
                        before = state()
                        alter(q, label, invalid, mixed, caps)
                        answer = send(q, 200 if label=="task" else 400)
                        assert answer["error"]["code"] == bad[label] and "result" not in answer
                        assert ("id" in answer) == (label not in invalid)
                        if label not in invalid:
                            assert answer["id"] == q["id"]
                        assert state() == before
                        revision = "1"
                        q = message("valid-"+label, "tools/call", **basic)
                    answer = send(q)
                    assert answer["id"] == q["id"] and answer["result"]["structuredContent"]["version"] == n+1
                    assert sql.execute("select version,assignee,operation from jobs where ticket=?", (label,)).fetchone() == (n+1,"Ada","op-"+label)
                    assert not state()[1]
                    report(label, rejected=revision_reason if label in invalid_revisions else bad.get(label), finalVersion=n+1)
        finally:
            p.stdin.close()
            if http:
                p.terminate()
            p.wait(timeout=6)
            if not http:
                assert p.returncode == 0


def alter(q, label, invalid, mixed, caps):
    if label == "long-id":
        q["id"] = "r"*2047
    if label in invalid:
        q["id"] = invalid[label]
    if label in mixed:
        q[label] = mixed[label]
    if label in ("sampling", "nested"):
        q["params"]["_meta"][caps] = {"sampling": False if label=="sampling" else {"tools":False}}
    if label in ("responses", "task"):
        q["params"]["inputResponses" if label=="responses" else "task"] = {}


for profile in (NOV,JUL):
    for transport in ("stdio","http"):
        with tempfile.TemporaryDirectory() as work:
            run(profile, transport, Path(work)/"queue.db")
