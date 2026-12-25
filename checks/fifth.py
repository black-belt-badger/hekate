"""Independent byte-level checks. A successful run characterizes the tested snapshot."""
import contextlib, fcntl, http.client, json, os, select, subprocess, sys
from pathlib import Path
peer = Path(sys.argv[1])
driver = peer.with_name("driver")
NOV, JUL = "2025-11-25","2026-07-28"
meta = {"io.modelcontextprotocol/protocolVersion": JUL,"io.modelcontextprotocol/clientCapabilities":{}}
info = {"name":"review","version":"4"}
caps = {"tools":{}}
num = {"type":"integer","minimum":-9007199254740991,"maximum":9007199254740991}
def shape(**fields):
    return {"type":"object","properties":fields,"required":list(fields),"additionalProperties":False}
text = {"type":"string"}
definition = {"name":"shop.quote","inputSchema":shape(region=text,units=num),
              "outputSchema":shape(cents=num,currency=text)}
def log(case,**observations):
    print(json.dumps({"case":case,**observations},ensure_ascii=False),flush=True)
def rpc(i,method,params):
    v={"jsonrpc":"2.0","method":method,"params":params}
    if i is not None:v["id"]=i
    return v
def line(v):
    return json.dumps(v,separators=(",",":")).encode()+b"\n"
def reply(p,i,v):
    p.stdin.write(line({"jsonrpc":"2.0","id":i,"result":v}))
    p.stdin.flush()
def read(stream):
    assert select.select([stream],[],[],3)[0],"no data from peer"
    return stream.readline()
@contextlib.contextmanager
def process(*argv):
    p=subprocess.Popen(argv,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,bufsize=0)
    try:yield p
    finally:
        if p.poll() is None:p.kill()
        p.wait(timeout=3)
def send(p,v):
    p.stdin.write(line(v))
    p.stdin.flush()
hello=rpc(1,"initialize",{"protocolVersion":NOV,"clientInfo":info,"capabilities":{}})
ready=rpc(None,"notifications/initialized",{})
ping=rpc(92,"ping",{})
with process(peer,"client","jul") as p:
    initial=json.loads(read(p.stdout))
    assert initial["method"]=="server/discover"
    send(p,ping)
    assert not read(p.stdout),"July must not answer reverse ping"
    log("July rejects reverse RPC without a reply")
for mode,expected in [("invalid",b"invalid limits"),("mismatch",b"endpoint profile mismatch"),("abandoned",b"constructed")]:
    with process(driver,mode) as p:
        err=read(p.stderr)
        assert expected in err,err
        send(p,ping)
        assert not read(p.stdout),"unacquired endpoint wrote a reply"
        log("unacquired endpoint was silent",mode=mode)
with process(driver,"partial") as p:
    fcntl.fcntl(p.stdout.fileno(),fcntl.F_SETPIPE_SZ,4096)
    init=json.loads(read(p.stdout))
    reply(p,init["id"],{"protocolVersion":NOV,"serverInfo":info,"capabilities":caps})
    assert json.loads(read(p.stdout))["method"]=="notifications/initialized"
    listing=json.loads(read(p.stdout))
    reply(p,listing["id"],{"tools":[definition]})
    err=read(p.stderr)
    assert b"Deadline" in err and b"PossiblyIssued" in err,err
    prefix=os.read(p.stdout.fileno(),4096)
    assert 0<len(prefix)<50000 and b"\n" not in prefix
    send(p,ping)
    suffix=read(p.stdout)
    assert not suffix,"frame appended after poison"
    log("poisoned output refuses November pong and cancellation",prefix_bytes=len(prefix),suffix_bytes=len(suffix))

def stdio(rev,messages):
    with process(peer,"server",rev) as p:
        raw,err=p.communicate(b"".join(map(line,messages)),timeout=4)
        assert p.returncode==0,err
        return [json.loads(v) for v in raw.splitlines()]

for rev,preamble in [("jul",[]),("nov",[hello,ready])]:
    def call(i,area,n):
        params={"name":"shop.quote","arguments":{"units":n,"region":area}}
        if rev=="jul":params["_meta"]=meta
        return rpc(i,"tools/call",params)
    ordinary=stdio(rev,preamble+[call(11,"north",0)])[-1]
    delayed=stdio(rev,preamble+[call(12,"slow",0)])[-1]
    assert ordinary["result"]["isError"] and delayed["result"]==ordinary["result"]
    valid=stdio(rev,preamble+[call(13,"slow",3)])[-1]
    assert valid["result"]["structuredContent"]["cents"]==750
    log(rev+" delayed accepts and refuses under normal rules")
    for value in [None,{"bad":1},7,"unrecognized"]:
        cursor=rpc(14,"tools/list",{"cursor":value,**({"_meta":meta} if rev=="jul" else {})})
        reply_obj=stdio(rev,preamble+[cursor])[-1]
        assert reply_obj["error"]["code"]==-32602,"invalid cursor accepted"
        log(rev+" rejected cursor",cursor=value)

for rev,params in [("nov",{}),("jul",{"_meta":meta})]:
    # The server is a separate process, so this also tests its actual response bytes.
    pre=[hello,ready] if rev=="nov" else []
    res=stdio(rev,pre+[rpc(21,"tools/list",params)])[-1]
    assert res["id"]==21 and "tools" in res["result"]
    log(rev+" healthy list control",id=res["id"])
if "--stdio-only" in sys.argv:sys.exit(0)
# Healthy HTTP control versus a valid 404 error for the same unknown method.
def post(port,body,hs):
    c=http.client.HTTPConnection("127.0.0.1",port,timeout=3)
    h={"Accept":"application/json, text/event-stream","Content-Type":"application/json",**hs}
    c.request("POST","/mcp",line(body),h)
    r=c.getresponse()
    data=r.read()
    code=r.status
    headers=dict((k.lower(),v) for k,v in r.getheaders())
    c.close()
    return code,headers,json.loads(data) if data else None

with process(peer,"http","nov") as p:
    port=int(read(p.stdout))
    status,headers,_=post(port,hello,{})
    assert status==200
    normal={"Mcp-Session-Id":headers["mcp-session-id"],"MCP-Protocol-Version":NOV}
    wrong=post(port,ready,{"Mcp-Session-Id":normal["Mcp-Session-Id"]})
    before=post(port,rpc(2,"tools/list",{}),normal)
    right=post(port,ready,normal)
    after=post(port,rpc(3,"tools/list",{}),normal)
    assert (wrong[0],before[0],right[0],after[0])==(400,409,202,200)
    assert wrong[2] is None and right[2] is None
    log("November initialized acceptance vs actual readiness",missing_version=wrong[0],
        list_before_ready=before[0],accepted=right[0],list_after=after[0])
    unknown=post(port,rpc(4,"example/unknown",{}),normal)
    healthy=post(port,rpc(5,"tools/list",{}),normal)
    called=post(port,rpc(6,"tools/call",{"name":"shop.quote","arguments":{"units":3,"region":"north"}}),normal)
    assert called[0]==200 and called[2]["result"]["structuredContent"]["cents"]==750
    duplicate=post(port,ready,normal)
    assert duplicate[0]==409 and duplicate[2] is None
    assert unknown[0]==200 and unknown[2]["error"]["code"]==-32601 and healthy[0]==200
    log("November live session returns HTTP 200 for an unknown method",status=unknown[0],
        code=unknown[2]["error"]["code"],next_list=healthy[0])
    p.stdin.write(b"stop\n")
    assert p.wait(timeout=3)==0

with process(peer,"http","jul") as p:
    port=int(read(p.stdout))
    for k in ["resources/read","prompts/get"]:
        params={"_meta":meta,**({"uri":"file:///sample"} if k=="resources/read" else {"name":"demo"})}
        hs={"Mcp-Method":k,"MCP-Protocol-Version":JUL}
        missing=post(port,rpc(1,k,params),hs)
        present=post(port,rpc(2,k,params),dict(hs,**{"Mcp-Name":params.get("uri",params.get("name"))}))
        assert (missing[0],missing[2]["error"]["code"])==(400,-32020)
        assert (present[0],present[2]["error"]["code"])==(404,-32601)
        log("July unsupported method vs missing required name",method=k,
            no_name=missing[0],with_name=present[0],error=present[2]["error"]["code"])
    p.stdin.write(b"stop\n")
    assert p.wait(timeout=3)==0

# Make the actual HTTP client process receive two content-equivalent-sized
# inner bodies through its documented bridge representation.
for char in ["a",'"']:
    with process(peer,"http-client","jul") as p:
        for method in ["server/discover","tools/list","tools/call"]:
            frame=json.loads(read(p.stdout))
            req=json.loads(frame["body"])
            assert req["method"]==method
            result={"resultType":"complete"}
            if method!="tools/call":
                result.update(ttlMs=1000,cacheScope="private")
                if method=="tools/list":result.update(tools=[definition])
                else:result.update(supportedVersions=[JUL],capabilities=caps)
            else:
                result.update(content=[{"type":"text","text":char*(36000 if char=="a" else 18000)}],
                              structuredContent={"currency":"PLN","cents":750})
            raw=line({"jsonrpc":"2.0","id":req["id"],"result":result}).decode().strip()
            outer={"status":200,"headers":[],"body":raw}
            send(p,dict(outer,exchange=frame["exchange"]))
            assert json.loads(read(p.stdout))=={"closed":frame["exchange"]}
        _,err=p.communicate(timeout=3)
        rc=p.returncode
        log("July HTTP bridge representation",character=char,inner=len(raw),outer=len(line(outer)),
            exit=rc,lost=b"TransportLost" in err)
        assert rc==0 and b"TransportLost" not in err,err[:200]
