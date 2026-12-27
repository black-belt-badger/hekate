"""One local HTTP exchange. A known status survives an unreadable entity."""
import http.client
import json
import sys


def publish(*parts):
    print(json.dumps(parts), flush=True)


def post(connection):
    headers, raw = json.loads(sys.stdin.buffer.readline())
    connection.request("POST", "/mcp", raw.encode("utf-8"), {
        **dict(headers), "Content-Type": "application/json",
        "Accept": "application/json, text/event-stream",
    })
    response = connection.getresponse()
    fields = [(k, v.strip(" \t")) for k, v in response.getheaders()]
    publish(response.status, fields)
    if sys.stdin.buffer.readline() != b"read\n":
        return
    try:
        body = response.read(1_048_577)
        if len(body) > 1_048_576:
            publish("lost", "")
        elif response.length not in (0, None):
            publish("short", "")
        elif body and response.headers.get_content_type() != "application/json":
            publish("media", "")
        else:
            publish("ok", body.decode("utf-8"))
    except http.client.IncompleteRead:
        publish("short", "")
    except (OSError, ValueError, http.client.HTTPException):
        publish("lost", "")


delete = sys.argv[2:] == ["delete"]
connection = http.client.HTTPConnection("127.0.0.1", int(sys.argv[1]), timeout=0.25 if delete else 6)
try:
    if delete:
        connection.request("DELETE", "/mcp", headers={
            "MCP-Protocol-Version": "2025-11-25", "Mcp-Session-Id": json.load(sys.stdin),
        })
        connection.getresponse().close()
    else:
        post(connection)
except (OSError, ValueError, http.client.HTTPException) as problem:
    sys.exit(type(problem).__name__)
finally:
    connection.close()
