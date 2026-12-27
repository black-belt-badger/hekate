"""Independent, line-oriented stdio client. Each date gets one connection."""
from pathlib import Path
import json
import signal
import subprocess
import sys
import tempfile


def expired(*_):
    raise TimeoutError("red stdio deadline exceeded")


def check(binary, date, cwd):
    info = {"name": "colour-reader", "version": "1"}
    july = date == "2026-07-28"
    meta = {"_meta": {"io.modelcontextprotocol/" + key: value for key, value in
                      dict(protocolVersion=date, clientCapabilities={}, clientInfo=info).items()}}
    # An unbuffered reader cannot hide stray bytes after the last JSON line.
    process = subprocess.Popen([binary, date], cwd=cwd, bufsize=0,
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE)

    def send(method, ident=None, **params):
        if july:
            params.update(meta)
        req = dict(jsonrpc="2.0", method=method, params=params)
        if ident is not None:
            req["id"] = ident
        process.stdin.write((json.dumps(req) + "\n").encode())
        process.stdin.flush()
        if ident is None:
            print(json.dumps(dict(date=date, request=req)), flush=True)
            return
        reply = json.loads(process.stdout.readline())
        print(json.dumps(dict(date=date, request=req, response=reply)), flush=True)
        assert reply["jsonrpc"] == "2.0" and reply["id"] == ident, reply
        assert ("result" in reply) != ("error" in reply), reply
        if july and "result" in reply:
            assert reply["result"]["resultType"] == "complete", reply
        return reply

    def valid(ident):
        result = send("tools/call", ident, name="red", arguments={})["result"]
        assert result.get("isError", False) is False, result
        assert result["content"] == [{"type": "text", "text": "#ff0000"}], result

    try:
        signal.alarm(15)
        if july:
            hello = send("server/discover", "discover")["result"]
            assert hello["supportedVersions"] == [date]
        else:
            hello = send("initialize", "hello", protocolVersion=date,
                         capabilities={}, clientInfo=info)["result"]
            assert hello["protocolVersion"] == date
            send("notifications/initialized")
        assert "tools" in hello["capabilities"]
        listing = send("tools/list", "list")["result"]
        tool, = listing["tools"]
        assert tool["name"] == "red" and "nextCursor" not in listing
        assert tool["inputSchema"] == dict(type="object", properties={}, required=[],
                                           additionalProperties=False)
        valid("first")
        valid("second")
        refusal = send("tools/call", "extra", name="red", arguments={"extra": True})["result"]
        assert refusal["isError"] is True and refusal["content"], refusal
        malformed = send("tools/call", "array", name="red", arguments=[])["error"]
        assert malformed["code"] == -32602, malformed
        valid("recovered")
        trailing, _ = process.communicate(timeout=5)
        assert process.returncode == 0 and trailing == b"", (process.returncode, trailing)
        print("PASS", date, "red twice, tool refusal, -32602, red again, clean EOF")
    finally:
        signal.alarm(0)
        if process.poll() is None:
            process.kill()
            process.wait(timeout=5)


if __name__ == "__main__":
    if not __debug__:
        sys.exit("enable assertions")
    signal.signal(signal.SIGALRM, expired)
    for version in ("2025-11-25", "2026-07-28"):
        with tempfile.TemporaryDirectory() as work:
            check(Path(sys.argv[1]).resolve(), version, work)
