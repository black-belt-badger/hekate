"""Dated peer regressions. Use real pipes and loopback requests, independent of the CLI."""
import os
import json
import subprocess as sp
import sys
import tempfile
from http.client import HTTPConnection
from pathlib import Path
from scenarios import JUL, NOV, PREFIX, Peer

if not __debug__:
    sys.exit("Enable assertions")

INFO = {"name": "review", "version": "1"}
HELLO = {"protocolVersion": NOV, "clientInfo": INFO, "capabilities": {}}
VER, CAPS, CLIENT = (PREFIX + k for k in ("protocolVersion", "clientCapabilities", "clientInfo"))
META = {VER: JUL, CAPS: {}, CLIENT: INFO}


def cases(date, via):
    if date == NOV:
        yield "empty", {}, -32602
        for key in HELLO:
            yield "missing-" + key, {k: v for k, v in HELLO.items() if k != key}, -32602
        yield "malformed-info", {**HELLO, "clientInfo": {"name": "review"}}, -32602
        yield "null-capabilities", {**HELLO, "capabilities": None}, -32602
        yield "ordinary", HELLO, 0
    else:
        yield "ordinary", {"_meta": META}, 0
        yield "no-info", {"_meta": {VER: JUL, CAPS: {}}}, 0
        yield "null-info", {"_meta": {**META, CLIENT: None}}, -32602
        yield "malformed-info", {"_meta": {**META, CLIENT: {"name": "review"}}}, -32602
        yield "no-capabilities", {"_meta": {VER: JUL, CLIENT: INFO}}, -32602
        yield "no-version", {"_meta": {CAPS: {}}}, -32602
        yield "no-metadata", {}, -32602
        yield "null-metadata", {"_meta": None}, -32602
        yield "other-version", {"_meta": {**META, VER: NOV}}, -32022
        if via == "http":
            yield "header-disagrees", {"_meta": {**META, VER: NOV}}, -32020


def run(date, via, path):
    http = via == "http"
    method = "initialize" if date == NOV else "server/discover"
    with sp.Popen([os.environ["HEKATE_TRIAGE_BIN"], "peer", via, date, path], stdin=sp.PIPE, stdout=sp.PIPE) as p:
        try:
            port = int(p.stdout.readline()) if http else None
            for i, (label, params, expected) in enumerate(cases(date, via), 1):
                req = {"jsonrpc": "2.0", "id": i, "method": method, "params": params}
                body = json.dumps(req).encode()
                status = None
                if http:
                    heads = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
                    if date == JUL:
                        heads["Mcp-Method"] = method
                        heads["MCP-Protocol-Version"] = NOV if label == "other-version" else JUL
                    conn = HTTPConnection("127.0.0.1", port, timeout=5)
                    try:
                        conn.request("POST", "/mcp", body, heads)
                        reply = conn.getresponse()
                        status = reply.status
                        assert status == (400 if expected else 200)
                        assert bool(reply.getheader("Mcp-Session-Id")) == (date == NOV and not expected)
                        answer = json.loads(reply.read())
                    finally:
                        conn.close()
                else:
                    p.stdin.write(body + b"\n")
                    p.stdin.flush()
                    answer = json.loads(p.stdout.readline())
                assert answer["id"] == i and answer["jsonrpc"] == "2.0"
                assert ("error" in answer) == bool(expected) and ("result" in answer) != bool(expected)
                if expected:
                    assert answer["error"]["code"] == expected and isinstance(answer["error"]["message"], str)
                    if expected == -32022:
                        assert answer["error"]["data"] == {"requested": NOV, "supported": [JUL]}
                elif date == JUL:
                    assert answer["result"]["supportedVersions"] == [JUL]
                    assert answer["result"]["resultType"] == "complete"
                else:
                    assert answer["result"]["protocolVersion"] == NOV
                print(json.dumps(dict(date=date, via=via, case=label, status=status, reply=answer)), flush=True)
            if not http:
                p.stdin.close()
                assert p.wait(timeout=4) == 0
        finally:
            if p.poll() is None:
                p.terminate()
            p.wait(timeout=4)


with tempfile.TemporaryDirectory() as work:
    db = Path(work) / "queue.db"
    for binding in ("stdio", "http"):
        # An error alone cannot show whether a hidden pairing was allocated.
        peer = Peer(db, NOV, binding == "http")
        try:
            for name, params, code in cases(NOV, binding):
                if code:
                    peer.handle(dict(jsonrpc="2.0", id=name, method="initialize", params=params), {})
                    assert not peer.sessions
        finally:
            peer.db.close()
        for revision in (NOV, JUL):
            run(revision, binding, db)
