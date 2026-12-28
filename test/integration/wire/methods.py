"""Verify GET and DELETE on the live Warp peer without losing the next list."""
from contextlib import closing
from http.client import HTTPConnection
from itertools import count
import json
from wire_helpers import JUL, NOV, hello, log, meta, process, read, rpc, stop, wire

if not __debug__:
    raise SystemExit("Enable assertions")


def exercise(mode, date):
    with process(mode, "nov" if date == NOV else "jul") as proc:
        port = read(proc)
        common = {"MCP-Protocol-Version": date}
        ids = count(1)

        def post(method, params):
            ident = None if method == "notifications/initialized" else next(ids)
            headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
            if method != "initialize":
                headers.update(common)
            if date == JUL:
                headers["Mcp-Method"] = method
                params = {**params, "_meta": meta}
            with closing(HTTPConnection("127.0.0.1", port, timeout=5)) as c:
                c.request("POST", "/mcp", wire(rpc(ident, method, params)), headers)
                reply = c.getresponse()
                body = reply.read()
                if ident is None:
                    assert reply.status == 202 and not body
                    return
                assert reply.status == 200
                if mode == "sse":
                    assert reply.headers.get_content_type() == "text/event-stream"
                    body, = [line[6:] for line in body.splitlines() if line.startswith(b"data: ")]
                result = json.loads(body)
                assert result["id"] == ident and "result" in result
                return reply.getheader("Mcp-Session-Id")

        if date == NOV:
            sid = post("initialize", hello["params"])
            assert sid
            common["Mcp-Session-Id"] = sid
            post("notifications/initialized", {})
        else:
            assert post("server/discover", {}) is None
        post("tools/list", {})
        for verb in ("GET", "DELETE"):
            with closing(HTTPConnection("127.0.0.1", port, timeout=5)) as c:
                c.request(verb, "/mcp", headers={"Accept": "text/event-stream", **common})
                reply = c.getresponse()
                assert reply.status == 405 and not reply.read()
                assert reply.headers.get_all("Allow") == ["POST"]
            post("tools/list", {})
            log(verb, date=date, mode=mode, status=405, allow="POST", after=200)
        stop(proc)


for binding in ("http", "sse"):
    for profile in (NOV, JUL):
        exercise(binding, profile)
