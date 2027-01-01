"""Two real ticket reads through a controlled single expiry on the first call."""
import http.server as http
import threading
import scenarios as peer
from queueops import NOV, JUL, closing, json, sp, exe, src, env, Path, tempfile, add, log


def trial(date, mode, db):
    events = []
    stalled = threading.Event()

    class Trial(http.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_DELETE(self):
            assert self.headers.get_all("Accept-Encoding") == ["identity"]
            assert date == NOV and service.retire(self.headers.get("Mcp-Session-Id"))
            events.append(("delete", 204, None, False))
            self.send_response(204)
            self.end_headers()

        def do_POST(self):
            assert self.headers.get_all("Accept-Encoding") == ["identity"]
            query = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            method = query["method"]
            sid = self.headers.get("Mcp-Session-Id")
            assert date != JUL or sid is None
            first = method == "tools/call" and not any(e[0] == method for e in events)
            expire = first and mode != "regular"
            if expire and date == NOV:
                assert service.retire(sid)
            retired = sid is not None and sid not in service.sessions
            status, fields, data = service.handle(query, self.headers)
            if expire and date == JUL:
                status, fields, data = 404, {}, None
            raw = peer.encode(data) if data is not None else b""
            media, extra = "application/json", 0
            if expire:
                assert status == 404
                if mode == "empty":
                    raw = b""
                elif mode == "text":
                    raw, media = b"Expired", "text/plain"
                elif mode == "utf8":
                    raw = b"\xff"
                elif mode in ("short", "stall", "short-chunk", "missing-chunk-end"):
                    raw, extra = b"{", 3
            ticket = query.get("params", {}).get("arguments", {}).get("ticket")
            events.append((method, status, ticket, retired))
            self.send_response(status)
            for name, value in fields.items():
                self.send_header(name, value)
            if raw:
                self.send_header("Content-Type", media)
            if expire and mode in ("short-chunk", "missing-chunk-end"):
                self.send_header("Transfer-Encoding", "chunked")
                raw = b"2\r\n{" if mode == "short-chunk" else b"1\r\n{\r\n"
            else:
                self.send_header("Content-Length", str(len(raw)+extra))
            self.end_headers()
            self.wfile.write(raw)
            if expire and mode == "stall":
                # Keep the entity open until the helper ends its socket read.
                self.connection.settimeout(12)
                assert self.connection.recv(1) == b""
                stalled.set()

    with http.HTTPServer(("127.0.0.1", 0), Trial) as host:
        def serve():
            nonlocal service
            service = peer.Peer(db, date, True)
            with closing(service.db):
                host.serve_forever(.01)
        service = None
        worker = threading.Thread(target=serve)
        worker.start()
        try:
            proc = sp.run([exe, date, "http", str(host.server_port), "show", "A", "B"],
                          cwd=src, env=env, input=b"", capture_output=True, timeout=18)
        finally:
            host.shutdown()
            worker.join()
    fault = mode != "regular"
    rows = list(map(json.loads, proc.stdout.splitlines()))
    assert rows[-1] == {"cleanup": "Clean"} and proc.returncode == int(fault), rows
    assert stalled.is_set() == (mode == "stall")
    calls = [e[2] for e in events if e[0] == "tools/call"]
    assert sorted(calls) == ["A", "B"]
    assert sum(e[3] for e in events) == int(date == NOV and fault)
    assert sum(e[0] == "initialize" for e in events) == (1 + int(fault) if date == NOV else 0)
    assert sum(e[0] == "delete" for e in events) == int(date == NOV)
    assert not service.sessions
    steps = {row["step"]: row for row in rows if "step" in row}
    assert sorted(steps) == ["A", "B"] and steps[calls[1]]["watch"] == "accepted"
    first = steps[calls[0]]
    assert first["watch"] == ("failed" if fault else "accepted")
    receipts = first["receipts"]
    assert all(r["release"] == "Released" for r in receipts)
    assert sum(r["purpose"] == "Recover" for r in receipts) == int(date == NOV and fault)
    cause, = [r["cause"] for r in receipts if r["purpose"] == "Invoke"]
    if date == NOV and fault:
        assert cause == "SessionExpired"
    elif fault:
        assert cause == {"text": "UnsupportedMedia", "short": "IncompleteBody",
                         "short-chunk": "IncompleteBody", "missing-chunk-end": "IncompleteBody",
                         "empty": "Uncorrelated", "utf8": "BodyLost", "stall": "BodyLost"}[mode]
    if fault:
        results = rows[-2]["details"]["results"]
        assert [x["key"] for x in results] == ["A","B"]
        by_key = {x["key"]: x for x in results}
        failed, recovered = map(by_key.get, calls)
        assert failed["outcome"] == "unresolved" and failed["details"] == dict(reason=cause, evidence=first["evidence"])
        assert recovered["outcome"] == "inspected"
        assert recovered["details"]["row"]["ticket"] == calls[1]
        assert recovered["details"]["row"]["title"] == "Ticket " + calls[1]
    log(date=date, case=mode, cause=cause, calls=calls, next="accepted", requests=events)


with tempfile.TemporaryDirectory() as work:
    db = Path(work)/"work.db"
    for key in ("A", "B"):
        add(db, key, "Ticket "+key)
    before = db.read_bytes()
    for day in (NOV, JUL):
        for case in ("regular", "empty", "text", "short", "utf8", "stall"):
            trial(day, case, db)
    for case in ("short-chunk", "missing-chunk-end"):
        trial(JUL, case, db)
    trial(NOV, "rpc", db)
    assert db.read_bytes() == before
