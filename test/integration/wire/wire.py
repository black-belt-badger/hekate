"""Independent, synthetic peers for the iteration four. No imported model tests."""
import json,sys,subprocess,contextlib,http.client,base64,select,time

exe=sys.argv[1]
JUL="2026-07-28"
NOV="2025-11-25"
prefix="io.modelcontextprotocol/"
info={"name":"review","version":"1"}
meta={prefix+"protocolVersion":JUL,prefix+"clientCapabilities":{}}
def msg(method,params,id=None):
    v={"jsonrpc":"2.0","method":method,"params":params}
    if id is not None:v["id"]=id
    return v
def log(label,data):
    print(json.dumps({"case":label,"observed":data},ensure_ascii=False),flush=True)
def reply(v):
    return json.dumps(v,separators=(",",":"))+"\n"

@contextlib.contextmanager
def worker(mode,revision):
    p=subprocess.Popen([exe,mode,revision],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
    try:yield p
    finally:
        if p.poll() is None:p.terminate()
        try:p.wait(2)
        except subprocess.TimeoutExpired:p.kill();p.wait()
def stdio(rev,lines):
    with worker("server",rev) as p:
        out,err=p.communicate("".join(map(reply,lines)),timeout=4)
        assert not err and p.returncode==0,(err,p.returncode)
        return [json.loads(x) for x in out.splitlines()]

hello=msg("initialize",{"protocolVersion":NOV,"capabilities":{},"clientInfo":info},1)
ready=msg("notifications/initialized",{})
for r,start in (("nov",[hello,ready]),("jul",[])):
    fields={"_meta":meta} if r=="jul" else {}
    note=msg("notifications/review-event",fields)
    ordinary=msg("tools/list",fields,73)
    observed=stdio(r,start+[note,ordinary])
    rows=observed[len(start)//2:]
    log(r+"-notification",[(v.get("id"),v.get("error",{}).get("code")) for v in rows])
    assert len(rows)==1 and rows[0]["id"]==73,"extra notification reply"
    malformed=msg("tools/call",dict(fields,name="shop.quote",arguments={"units":3,"region":"north"}),True)
    result=stdio(r,start+[malformed])[-1]
    log(r+"-boolean-id",result)
    assert "id" not in result and result["error"]["code"]==-32600
    wrong=msg("tools/call",dict(fields,name="shop.quote",arguments=[1,2]),84)
    res=stdio(r,start+[wrong])[-1]
    log(r+"-nonobject-arguments",res)
    assert res["error"]["code"]==-32602
bad=stdio("nov",[msg("initialize",{},1)])[0]
log("nov-empty-initialize",bad)
assert bad["error"]["code"]==-32602
with worker("client","nov") as p:
    initial=json.loads(p.stdout.readline())
    print(reply({"jsonrpc":"2.0","id":initial["id"],"result":{"protocolVersion":NOV,
          "capabilities":{"tools":{}},"serverInfo":info}}),end="",file=p.stdin,flush=True)
    assert json.loads(p.stdout.readline())["method"]=="notifications/initialized"
    listing=json.loads(p.stdout.readline())
    assert listing["method"]=="tools/list"
    print(reply({"jsonrpc":"2.0","id":listing["id"],"method":"ping"}),end="",file=p.stdin,flush=True)
    pong=json.loads(p.stdout.readline())
    assert pong=={"jsonrpc":"2.0","id":listing["id"],"result":{}}
    print(reply(msg("notifications/tools/list_changed",{})),end="",file=p.stdin,flush=True)
    number={"type":"integer","minimum":-9007199254740991,"maximum":9007199254740991}
    def schema(**fields):
        return {"type":"object","properties":fields,"required":list(fields),"additionalProperties":False}
    string={"type":"string"}
    definition={"name":"shop.quote","inputSchema":schema(region=string,units=number),
                "outputSchema":schema(currency=string,cents=number)}
    def answer(p,req,result):
        print(reply({"jsonrpc":"2.0","id":req["id"],"result":result}),end="",file=p.stdin,flush=True)
    answer(p,listing,{"tools":[definition]})
    call=json.loads(p.stdout.readline())
    assert call["method"]=="tools/call"
    answer(p,call,{"content":[],"structuredContent":{"currency":"PLN","cents":750}})
    assert p.wait(timeout=3)==0 and not p.stdout.read()
    log("nov-interleaved-ping",{"pong":pong,"call":call["id"],"completed":True})

for rev,preamble in (("nov",[hello,ready]),("jul",[])):
    fields={"_meta":meta} if rev=="jul" else {}
    slow=msg("tools/call",dict(fields,name="shop.quote",arguments={"region":"slow","units":3}),401)
    stop=msg("notifications/cancelled",{"requestId":401})
    later=msg("tools/list",fields,402)
    responses=stdio(rev,preamble+[slow,stop,later])
    assert [r["id"] for r in responses]==([1,402] if rev=="nov" else [402]),"handler cancellation lost"
    log(rev+"-cancel-handler-and-drain",[r["id"] for r in responses])
with worker("server","jul") as p:
    p.stdin.write("x"*65537)
    p.stdin.flush()
    assert p.wait(timeout=3)!=0 and "frame limit" in p.stderr.read()
    log("oversized-unterminated-line","rejected before newline")

with worker("silent","jul") as p:
    req=json.loads(p.stdout.readline())
    assert req["method"]=="server/discover"
    began=time.monotonic()
    ready,_,_=select.select([p.stdout],[],[],3)
    assert ready
    line=p.stdout.readline()
    assert line,"missing timeout cancellation"
    cancel=json.loads(line)
    assert cancel["method"]=="notifications/cancelled" and cancel["params"]["requestId"]==req["id"]
    assert p.wait(timeout=2)!=0 and "Deadline" in p.stderr.read() and not p.stdout.read()
    log("bounded-silence",{"seconds":round(time.monotonic()-began,3),"cancel":cancel})

# Restrict the pipe to less than the next serialized request. Stop reading until
# the writer's deadline fires, then prove no cancellation was appended to a prefix.
with worker("blocked","jul") as p:
    import fcntl
    fcntl.fcntl(p.stdout.fileno(),fcntl.F_SETPIPE_SZ,4096)
    for result in [{"supportedVersions":[JUL],"capabilities":{"tools":{}}},{"tools":[definition]}]:
        req=json.loads(p.stdout.readline())
        answer(p,req,dict(result,resultType="complete",ttlMs=0,cacheScope="private"))
    assert p.wait(timeout=3)!=0
    prefix_bytes=p.stdout.read()
    assert 0<len(prefix_bytes)<50000 and "notifications/cancelled" not in prefix_bytes
    assert "Deadline" in p.stderr.read()
    log("blocked-partial-write",{"bytes":len(prefix_bytes),"control":False})

if "--stdio-only" in sys.argv: sys.exit(0)
with worker("http","jul") as p:
    port=int(p.stdout.readline())
    def post(request,headers):
        c=http.client.HTTPConnection("127.0.0.1",port,timeout=4)
        hs={"Accept":"application/json, text/event-stream","Content-Type":"application/json",
            "MCP-Protocol-Version":JUL,"Mcp-Method":request["method"],**headers}
        c.request("POST","/mcp",reply(request).encode(),hs)
        r=c.getresponse()
        data=r.read()
        c.close()
        return [r.status,json.loads(data) if data else None]
    request=msg("tools/call",{"_meta":meta,"name":"shop.quote","arguments":{"units":3,"region":"north"}},9)
    def sentinel(v):return "=?base64?"+base64.b64encode(v.encode()).decode()+"?="
    headers={"Mcp-Name":"shop.quote","Mcp-Param-Region":"north"}
    raw=post(request,headers)
    encoded=post(dict(request,id=10),dict(headers,**{"Mcp-Param-Region":sentinel("north")}))
    log("jul-plain-and-encoded-same-value",[raw,encoded])
    assert raw[0]==200 and encoded[0]==200 and encoded[1]["result"]==raw[1]["result"]
    # A missing argument with the mirror still present.
    original=msg("tools/call",{"_meta":meta,"name":"shop.quote","arguments":{"units":3}},11)
    absent=post(original,headers)
    log("jul-header-without-corresponding-body-property",absent)
    assert absent[0]==400 and absent[1]["error"]["code"]==-32020
    literal="=?base64?YWJj?="
    for case,region in enumerate(["Łódź",literal," padded "],12):
        changed=msg("tools/call",{"_meta":meta,"name":"shop.quote","arguments":{"units":3,"region":region}},case)
        accepted=post(changed,{"Mcp-Name":sentinel("shop.quote"),"Mcp-Param-Region":sentinel(region)})
        assert accepted[0]==200 and accepted[1]["result"]["structuredContent"]["cents"]==750
    malformed=post(dict(request,id=20),dict(headers,**{"Mcp-Param-Region":"=?base64?%%%?="}))
    assert malformed[0]==400 and malformed[1]["error"]["code"]==-32020
    log("jul-encoded-name-and-parameters",{"valid":3,"malformed":malformed[0]})
    print("stop",file=p.stdin,flush=True)
    assert p.wait(timeout=4)==0


with worker("disconnect","jul") as p:
    port=int(p.stdout.readline())
    def start_stream(i,units=3):
        c=http.client.HTTPConnection("127.0.0.1",port,timeout=3)
        hs={"Accept":"application/json, text/event-stream","Content-Type":"application/json",
            "MCP-Protocol-Version":JUL,"Mcp-Method":"tools/call","Mcp-Name":"shop.quote","Mcp-Param-Region":"slow"}
        body=msg("tools/call",{"_meta":meta,"name":"shop.quote","arguments":{"units":units,"region":"slow"}},i)
        c.request("POST","/mcp",reply(body).encode(),hs)
        r=c.getresponse()
        assert r.status==200 and r.readline()==b": open\n" and r.readline()==b"\n"
        assert r.readline()==b": pending\n"
        return c,r
    c,r=start_stream(71)
    r.close()
    c.close()
    c,r=start_stream(72)
    replies=[json.loads(line[6:]) for line in r.read().splitlines() if line.startswith(b"data: ")]
    assert len(replies)==1 and replies[0]["id"]==72
    c.close()
    c,r=start_stream(73,0)
    r.close()
    c.close()
    c,r=start_stream(74,0)
    refused=[json.loads(line[6:]) for line in r.read().splitlines() if line.startswith(b"data: ")]
    assert len(refused)==1 and refused[0]["id"]==74 and refused[0]["result"]["isError"]
    c.close()
    print("stop",file=p.stdin,flush=True)
    count=int(p.stdout.readline())
    log("jul-live-stream-disconnect",{"handler_effects":count,"healthy_id":72,"refusal_id":74})
    assert count==1 and p.wait(timeout=3)==0
