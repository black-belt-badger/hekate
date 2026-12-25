"""Independent MCP peer. No Haskell fixtures or generated protocol objects."""
import base64
import contextlib
import http.client
import json
import subprocess
import sys
from pathlib import Path

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"examples"))
from relay import exchange
peer, trace = sys.argv[1:3]
NOV, JUL = "2025-11-25", "2026-07-28"
prefix = "io.modelcontextprotocol/"
info = {"name":"independent-python","version":"1"}
caps = {"tools":{}}
limit = 9007199254740991
number = {"type":"integer","minimum":-limit,"maximum":limit}
text = {"type":"string"}
def shape(**ps):
    return {"type":"object","properties":ps,"required":list(ps),"additionalProperties":False}
definition = {"name":"shop.quote","inputSchema":shape(units=number,region=text),
              "outputSchema":shape(cents=number,currency=text)}
price = {"currency":"PLN","cents":750}
meta = {prefix+"protocolVersion":JUL,prefix+"clientInfo":info,prefix+"clientCapabilities":{}}

def log(way, **data):
    with Path(trace).open("a") as out:
        print(json.dumps({"direction":way,**data},ensure_ascii=False),file=out)

@contextlib.contextmanager
def process(mode,rev):
    p = subprocess.Popen([peer,mode,"nov" if rev == NOV else "jul"],stdin=subprocess.PIPE,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE,text=True,encoding="utf-8")
    try:
        yield p
        p.stdin.close()
        assert p.wait(timeout=5) == 0,p.stderr.read()
        assert p.stdout.read() == ""
    finally:
        if p.poll() is None:
            p.kill()
            p.wait()

def write(p,v):
    log("python to haskell",body=v)
    print(json.dumps(v,ensure_ascii=False),file=p.stdin,flush=True)

def read(p):
    line = p.stdout.readline()
    assert line, p.stderr.read()
    v = json.loads(line)
    log("haskell to python",body=v)
    return v

def client_under_test(rev):
    expected = (["initialize","notifications/initialized"] if rev == NOV else ["server/discover"])
    seen = set()
    with process("client",rev) as p:
        for method in expected+["tools/list","tools/call"]:
            request = read(p)
            assert request["jsonrpc"] == "2.0" and request["method"] == method
            params = request["params"]
            if rev == JUL:
                assert params["_meta"][prefix+"protocolVersion"] == JUL
                assert params["_meta"][prefix+"clientCapabilities"] == {}
            if method == "notifications/initialized":
                assert "id" not in request
                continue
            rid = request["id"]
            assert rid not in seen
            seen.add(rid)
            result = {}
            if method == "initialize":
                assert params["protocolVersion"] == NOV and params["capabilities"] == {}
                result = {"protocolVersion":NOV,"serverInfo":info,"capabilities":caps}
            elif method == "server/discover":
                result = {"supportedVersions":[JUL],"capabilities":caps}
            elif method == "tools/list":
                result = {"tools":[definition]}
            elif method == "tools/call":
                assert params["name"] == "shop.quote" and params["arguments"] == {"units":3,"region":"north"}
                result = {"content":[{"type":"text","text":"three units"}],"structuredContent":price}
            if rev == JUL:
                result["resultType"] = "complete"
                if method != "tools/call":
                    result.update(cacheScope="private",ttlMs=0)
            write(p,{"jsonrpc":"2.0","id":rid,"result":result})
    print("PASS independent stdio server -> public client",rev)

def exercise(mode,rev):
    via_http = mode != "server"
    with process(mode,rev) as p:
        session = None
        if via_http:
            port = int(p.stdout.readline())
        seq = 0
        def ask(method, params=None, *, status=200, error=None, mirror=True, missing=False):
            nonlocal seq,session
            seq += 1
            notify = method == "notifications/initialized"
            params = dict(params or {})
            if rev == JUL and not missing:
                params["_meta"] = meta
            body = {"jsonrpc":"2.0","method":method,"params":params}
            if not notify:
                body["id"] = seq
            if via_http:
                hs = {"Accept":"application/json, text/event-stream","Content-Type":"application/json"}
                if rev == JUL:
                    hs.update({"MCP-Protocol-Version":JUL,"Mcp-Method":method})
                    if method == "tools/call":
                        hs["Mcp-Name"] = "shop.quote"
                        if mirror:
                            area = params["arguments"]["region"]
                            if not area.isascii():
                                area = "=?base64?"+base64.b64encode(area.encode()).decode()+"?="
                            hs["Mcp-Param-Region"] = area
                elif session is not None:
                    hs.update({"MCP-Protocol-Version":NOV,"Mcp-Session-Id":session})
                log("python POST",headers=hs,body=body)
                conn = http.client.HTTPConnection("127.0.0.1",port,timeout=4)
                conn.request("POST","/mcp",json.dumps(body).encode(),hs)
                res = conn.getresponse()
                raw = res.read()
                conn.close()
                assert res.status == status,(status,res.status,raw)
                if method == "initialize":
                    session = res.getheader("Mcp-Session-Id")
                    assert session
                log("warp reply",status=res.status,raw=raw.decode(),contentType=res.getheader("Content-Type"))
                if notify:
                    assert not raw
                    return
                if mode == "sse" and status == 200:
                    assert res.getheader("Content-Type") == "text/event-stream"
                    raw = raw.removeprefix(b": open\n\n").replace(b": pending\n\n",b"")
                    assert raw.startswith(b"data: ") and raw.endswith(b"\n\n")
                    raw = raw[6:-2]
                else:
                    assert res.getheader("Content-Type") == "application/json"
                reply = json.loads(raw)
            else:
                write(p,body)
                if notify:
                    return
                reply = read(p)
            assert reply["id"] == seq and reply["jsonrpc"] == "2.0"
            if error is not None:
                assert reply["error"]["code"] == error and "result" not in reply
                return
            assert "error" not in reply
            value = reply["result"]
            if rev == JUL:
                assert value["resultType"] in ["complete","input_required"]
            return value
        def call(region="Łódź",n=3,**kw):
            return ask("tools/call",{"name":"shop.quote","arguments":{"units":n,"region":region}},**kw)
        if rev == NOV:
            result = ask("initialize",{"protocolVersion":NOV,"clientInfo":info,"capabilities":{}})
            assert result["protocolVersion"] == NOV and "instructions" in result and "instructions" not in result["serverInfo"]
            ask("notifications/initialized",status=202)
            assert ask("ping") == {}
        else:
            assert call()["structuredContent"] == price  # July direct first use
            assert ask("server/discover")["supportedVersions"] == [JUL]
            ask("tools/list",missing=True,status=400,error=-32602)
            ask("ping",status=404,error=-32601)
            if via_http:
                call(mirror=False,status=400,error=-32020)
        page = ask("tools/list")
        item, = page["tools"]
        assert item["name"] == definition["name"]
        assert set(item["inputSchema"]["required"]) == {"units","region"}
        if rev == JUL:
            assert page["cacheScope"] == "private" and page["ttlMs"] == 10000
            if via_http:
                assert item["inputSchema"]["properties"]["region"]["x-mcp-header"] == "Region"
        value = call()
        assert value["structuredContent"] == price and json.loads(value["content"][0]["text"]) == price
        assert call(n=0)["isError"] and call(n=2**53)["isError"]
        if rev == JUL:
            step = call("wait")
            assert step["resultType"] == "input_required"
            original = {"name":"shop.quote","arguments":{"units":3,"region":"wait"},"requestState":step["requestState"]}
            assert ask("tools/call",original)["structuredContent"] == price
            assert ask("tools/call",original)["isError"]
        if via_http:
            print("stop",file=p.stdin,flush=True)
    print("PASS independent client ->",mode,rev)

for revision in [NOV,JUL]:
    client_under_test(revision)
    exercise("server",revision)
    if "--stdio-only" not in sys.argv:
        for kind in ["http","sse"]:
            exercise(kind,revision)

def round_trip(mode,rev):
    """Only transport adaptation. Both endpoints execute the public Haskell code."""
    with process(mode,rev) as server, process("http-client",rev) as client:
        port = int(server.stdout.readline())
        expected = ["initialize","notifications/initialized"] if rev == NOV else ["server/discover"]
        for method in expected+["tools/list","tools/call"]:
            frame = read(client)
            body = json.loads(frame["body"])
            assert body["method"] == method
            hs = dict(frame["headers"])
            if rev == JUL and method == "tools/call":
                assert hs["Mcp-Param-Region"] == "north"
            outcome = exchange(port,frame,lambda:read(client),lambda obj:write(client,obj))
            assert outcome["status"] == (202 if method == "notifications/initialized" else 200)
            assert outcome["stream"] == (mode=="sse" and outcome["status"]==200)
            log("http exchange",mode=mode,method=method,**outcome)
        print("stop",file=server.stdin,flush=True)
    print("PASS public Haskell client to Warp via Python",mode,rev)

if "--stdio-only" not in sys.argv:
    for revision in [NOV,JUL]:
        for kind in ["http","sse"]:
            round_trip(kind,revision)


def stdio_round_trip(rev):
    with process("server",rev) as server, process("client",rev) as client:
        flow=["initialize","notifications/initialized"] if rev==NOV else ["server/discover"]
        for method in flow+["tools/list","tools/call"]:
            request=read(client)
            assert request["method"]==method
            write(server,request)
            if "id" in request:
                response=read(server)
                assert response["id"]==request["id"]
                write(client,response)
        assert response["result"]["structuredContent"]==price
        assert client.wait(timeout=4)==0, client.stderr.read()
    print("PASS public Haskell client to separate Haskell stdio server",rev)

for revision in [NOV,JUL]:
    stdio_round_trip(revision)
