"""Exercise the packaged queue through /mcp, including abandoned handshakes."""
import json
import os
import subprocess as sp
import sys
import tempfile
from contextlib import closing
from http.client import HTTPConnection
from itertools import count
from pathlib import Path
import scenarios as peer


class Census(peer.Peer):
    def record(self, action):
        with open(os.environ["CENSUS"], "a") as sink:
            print(json.dumps([action, len(self.sessions), sum(self.sessions.values())]), file=sink)

    def retire(self, sid):
        removed = super().retire(sid)
        self.record("retired" if removed else "unknown")
        return removed

    def handle(self, request, headers):
        answer = super().handle(request, headers)
        self.record(request["method"])
        return answer


def methods(port, date, census):
    ids = count(1)

    def exchange(verb, fields, status, message=None):
        headers = {"Accept": "application/json, text/event-stream", "Content-Type": "application/json", **fields}
        if verb == "GET":
            headers["Accept"] = "text/event-stream"
        with closing(HTTPConnection("127.0.0.1", port, timeout=5)) as c:
            c.request(verb, "/mcp", peer.encode(message) if message else None, headers)
            r = c.getresponse()
            body = r.read()
            assert r.status == status, (verb, status, r.status)
            if status in (204, 405):
                assert not body
            if status == 204:
                assert r.getheader("Content-Length") is None
            if status == 405:
                assert r.getheader("Allow") == ("POST" if date == peer.JUL else "POST, DELETE")
            if status == 200:
                response = json.loads(body)
                assert response["id"] == message["id"] and response["result"]
            return r.getheader("Mcp-Session-Id")

    def initialize():
        sid = exchange("POST", {}, 200, dict(jsonrpc="2.0", id=next(ids), method="initialize",
            params=dict(protocolVersion=date, clientInfo=dict(name="observer", version="1"), capabilities={})))
        assert sid
        return {"Mcp-Session-Id": sid, "MCP-Protocol-Version": date}

    def ready(fields):
        exchange("POST", fields, 202, dict(jsonrpc="2.0", method="notifications/initialized"))

    meta = {}
    if date == peer.NOV:
        h = initialize()
        ready(h)
    else:
        h = {"Mcp-Method": "tools/list", "MCP-Protocol-Version": date}
        meta = {peer.PREFIX+"protocolVersion": date, peer.PREFIX+"clientCapabilities": {}}
    def listing(fields, status=200):
        query = dict(jsonrpc="2.0", id=next(ids), method="tools/list", params={"_meta": meta})
        exchange("POST", fields, status, query)

    listing(h)
    exchange("GET", h, 405)
    listing(h)
    july = date == peer.JUL
    exchange("DELETE", h, 405 if july else 204)
    listing(h, 200 if july else 404)
    print(json.dumps(dict(date=date, case="methods", get=405, delete=405 if july else 204,
                          after=200 if july else 404)))
    if july:
        return
    exchange("DELETE", h, 404)
    active = initialize()
    ready(active)
    abandoned = [initialize() for _ in range(15)]
    listing(active)
    last = initialize()
    listing(abandoned[0], 404)
    listing(active)
    ready(last)
    listing(last)
    stats = list(map(json.loads, census.read_text().splitlines()))
    assert max(n for _, n, _ in stats) == 16 and stats[-1] == ["tools/list", 16, 2]
    print(json.dumps(dict(date=date, case="capacity", active=2, pending=14, evicted=1)))


def run():
    assert __debug__
    exe = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as work:
        db = Path(work)/"queue.db"
        sp.run([os.environ["HEKATE_TRIAGE_BIN"], "peer", "add", db, "A", "Calendar"], check=True)
        before = db.read_bytes()
        for date in (peer.NOV, peer.JUL):
            census = Path(work)/date
            with sp.Popen([sys.executable, "-B", __file__, "http", date, db],
                          env={**os.environ, "CENSUS": str(census)}, stdout=sp.PIPE) as p:
                try:
                    port = int(p.stdout.readline())
                    offset = 0
                    for i in range(1, 13):
                        result = sp.run([exe, date, "http", str(port), "show", "A"],
                                        input=b"", capture_output=True, timeout=12, check=True)
                        rows = list(map(json.loads, result.stdout.splitlines()))
                        assert rows[-1] == {"cleanup": "Clean"} and rows[-2]["outcome"] == "inspected"
                        assert rows[-2]["details"]["row"]["title"] == "Calendar"
                        log = list(map(json.loads, census.read_text().splitlines()))
                        current, offset = log[offset:], len(log)
                        assert sum(a == "tools/call" for a, _, _ in current) == 1
                        if date == peer.NOV:
                            assert current[-2:] == [["tools/call", 1, 1], ["retired", 0, 0]]
                        else:
                            assert all(n == 0 and a != "retired" for a, n, _ in current)
                        print(json.dumps(dict(date=date, case="exit", number=i, remaining=current[-1][1])))
                    methods(port, date, census)
                finally:
                    p.terminate()
                    p.wait(timeout=5)
        assert before == db.read_bytes()


if __name__ == "__main__":
    if sys.argv[1] == "http":
        peer.main(Census)
    else:
        run()
