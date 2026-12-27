"""Pending November handshakes, retirement and a two-reader CLI under eviction."""
from contextlib import closing
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, HTTPServer
from itertools import count
import json
from pathlib import Path
import subprocess as sp
import tempfile
import threading
from queueops import NOV, add, endpoint, env, log, src

ids = count(1000)
session = "Mcp-Session-Id"
version = "MCP-Protocol-Version"
ready = "notifications/initialized"


def exchange(port, verb, fields, raw=None):
    with closing(HTTPConnection("127.0.0.1", port, timeout=6)) as c:
        c.request(verb, "/mcp", raw, fields)
        r = c.getresponse()
        data = r.read()
        if r.status == 204:
            assert not data and r.getheader("Content-Length") is None
        return r.status, r.headers, data


def post(port, fields, method, params, expected):
    message = dict(jsonrpc="2.0", method=method, params=params)
    if method != ready:
        message["id"] = next(ids)
    headers = {"Accept": "application/json, text/event-stream", "Content-Type": "application/json", **fields}
    code, response, data = exchange(port, "POST", headers, json.dumps(message).encode())
    assert code == expected, (method, code, expected)
    if method == ready:
        assert data == b""
    else:
        body = json.loads(data)
        assert body["id"] == message["id"] and ("result" in body) == (expected == 200)
    return response


def start(port):
    params = dict(clientInfo=dict(name="observer", version="1"), capabilities={}, protocolVersion=NOV)
    sid = post(port, {}, "initialize", params, 200).get(session)
    assert sid
    return {session: sid, version: NOV}


def retire(port, fields, expected=204):
    code, _, data = exchange(port, "DELETE", fields)
    assert code == expected and not data, (code, expected)


def methods(port):
    for field in (session, version):
        for suffix in ("", " ", "\t", " \t "):
            h = start(port)
            post(port, h, ready, {}, 202)
            padded = {**h, field: h[field] + suffix}
            post(port, padded, "tools/list", {}, 200)
            retire(port, padded)
            post(port, h, "tools/list", {}, 404)
            retire(port, h, 404)
            log(case="padding", field=field, suffix=suffix, delete=204, length=None, after=404)

        h = start(port)
        post(port, h, ready, {}, 202)
        for value in (h[field], "other"):
            # Distinct key casing keeps both entries on the wire.
            duplicate = {**h, field.swapcase(): value + "\t"}
            retire(port, duplicate, 400)
            post(port, duplicate, "tools/list", {}, 400)
        internal = h[field][:3] + " " + h[field][3:]
        retire(port, {**h, field: internal}, 404 if field == session else 400)
        post(port, h, "tools/list", {}, 200)
        retire(port, h)
        log(case="duplicate", field=field, equal=400, different=400, after=200)

    for why in ("evicted", "deleted"):
        h = start(port)
        post(port, h, ready, {"_meta": None}, 400)
        if why == "evicted":
            for _ in range(16):
                start(port)
        else:
            retire(port, h)
        post(port, h, ready, {"_meta": []}, 400)
        post(port, h, ready, {}, 404)
        post(port, h, "tools/list", {}, 404)
        log(case=why, malformed=400, ready=404, after=404)


def paired(db, scenario):
    # Withhold the first successful handshake reply while the real queue
    # accepts other sessions. One control recreates only the old HTTP status.
    seen = []
    with endpoint(db, NOV, "http") as command:
        backend = int(command[-1])

        class Relay(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def forward(self):
                raw = self.rfile.read(int(self.headers["Content-Length"])) if self.command == "POST" else None
                method = json.loads(raw)["method"] if raw else self.command
                headers = {k: v for k,v in self.headers.items()
                           if k.lower() not in ("connection", "host", "content-length")}
                status, fields, data = exchange(backend, self.command, headers, raw)
                if method == "initialize" and not seen:
                    if scenario == "delete":
                        retire(backend, {session: fields[session], version: NOV})
                    else:
                        for _ in range(15 if scenario == "retain" else 16):
                            start(backend)
                forwarded = 400 if scenario == "old-status" and method == ready and status == 404 else status
                seen.append((method, status, forwarded))
                self.send_response(forwarded)
                for k,v in fields.items():
                    if k.lower() in ("mcp-session-id", "content-type"):
                        self.send_header(k,v)
                if status != 204:
                    self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            do_POST = do_DELETE = forward

        with HTTPServer(("127.0.0.1", 0), Relay) as server:
            runner = threading.Thread(target=server.serve_forever, args=(.01,))
            runner.start()
            try:
                cmd = command[:-1] + [str(server.server_port), "show", "A", "B"]
                p = sp.run(cmd, input=b"", env=env, cwd=src, capture_output=True, timeout=20)
            finally:
                server.shutdown()
                runner.join()

    first, second, result, cleanup = map(json.loads, p.stdout.splitlines())
    assert cleanup == {"cleanup": "Clean"} and {first["step"],second["step"]} == {"A","B"}
    success = scenario == "retain"
    repair = scenario in ("evict", "delete")
    assert p.returncode == int(not success)
    assert result["outcome"] == ("inspected" if success else "unresolved")
    phases = sorted([first["phase"], second["phase"]])
    expected = (["Complete", "Complete"] if success else ["Complete", "Terminated SessionExpired"] if repair
                else ["Terminated InvalidEnvelope", "Terminated ReconnectRequired"])
    assert phases == expected, (scenario, seen, first, second)
    assert seen[1] == (ready, 202 if success else 404, 202 if success else 404 if repair else 400)
    assert sum(m == "initialize" for m,_,_ in seen) == 1 + int(repair)
    repairs = sum(r["purpose"] == "Recover" for turn in (first,second) for r in turn["receipts"])
    assert repairs == int(repair)
    calls = sum(m == "tools/call" for m,_,_ in seen)
    assert calls == (2 if success else int(repair))
    for turn in (first,second):
        assert turn["methods"].count("tools/call") == int(turn["phase"] == "Complete")
    if not success:
        results = result["details"]["results"]
        assert [x["key"] for x in results] == ["A","B"]
        for turn in (first,second):
            key = turn["step"]
            item, = [x for x in results if x["key"] == key]
            if turn["watch"] == "accepted":
                assert item["outcome"] == "inspected"
                assert item["details"]["row"] == dict(ticket=key,title="Ticket "+key,version=1,assignee="",operation="")
            else:
                assert item["outcome"] == "unresolved"
                assert item["details"] == dict(reason=turn["phase"].removeprefix("Terminated "),evidence=turn["evidence"])
    log(case="pair-" + scenario, statuses=seen, phases=phases, repairs=repairs, calls=calls)


with tempfile.TemporaryDirectory() as work:
    path = Path(work)/"queue.db"
    for key in ("A","B"):
        add(path, key, "Ticket " + key)
    before = path.read_bytes()
    with endpoint(path, NOV, "http") as command:
        methods(int(command[-1]))
    for case in ("retain", "evict", "delete", "old-status"):
        paired(path, case)
    assert before == path.read_bytes()
