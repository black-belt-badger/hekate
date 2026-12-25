"""Independent public wire regressions for iteration six."""
import contextlib,subprocess,json,base64,http.client,sys,time,select
from pathlib import Path
peer=Path(sys.argv[1] if len(sys.argv)>1 else 'build/peer').resolve()
NOV,JUL="2025-11-25","2026-07-28"
prefix="io.modelcontextprotocol/"
meta={prefix+"protocolVersion":JUL,prefix+"clientCapabilities":{}}
info=dict(name="review",version="6")
def wire(v):return json.dumps(v,separators=(",",":"),ensure_ascii=False).encode()
def log(case,**vals):print(json.dumps(dict(case=case,**vals)),flush=True)
def rpc(i,m,p):
    return dict(jsonrpc="2.0",method=m,params=p,**({} if i is None else dict(id=i)))
hello=rpc(1,"initialize",dict(protocolVersion=NOV,clientInfo=info,capabilities={}))
ready=rpc(None,"notifications/initialized",{})
@contextlib.contextmanager
def process(mode,rev):
    p=subprocess.Popen([peer,mode,rev],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,bufsize=0)
    try:yield p
    finally:
        if p.poll() is None:p.kill()
        p.wait(timeout=3)
def send(p,obj):
    data=memoryview(wire(obj)+b"\n")
    while data:data=data[p.stdin.write(data):]
def read(p):
    assert select.select([p.stdout],[],[],3)[0],"no data from peer"
    b=p.stdout.readline()
    assert b,p.stderr.read()
    return json.loads(b)
def run(rev,requests):
    with process("server",rev) as p:
        raw,err=p.communicate(b"\n".join(map(wire,requests))+b"\n",timeout=5)
        assert not p.returncode,err
        return [json.loads(x) for x in raw.splitlines()]
def post(port,msg,headers):
    c=http.client.HTTPConnection("127.0.0.1",port,timeout=4)
    c.request("POST","/mcp",wire(msg),{"Content-Type":"application/json","Accept":"application/json, text/event-stream",**headers})
    r=c.getresponse()
    data=r.read()
    c.close()
    return r.status,dict((k.lower(),v) for k,v in r.getheaders()),json.loads(data) if data else None

# Account for escaping and the complete correlated fallback before admission.
base=len(wire(dict(jsonrpc="2.0",id="",error=dict(code=-32603,message="Internal error"))))
for delta in [-1,0,1]:
    ident='"'+'a'*(65536-base-2+delta)
    big=rpc(ident,"unimplemented",{})
    assert len(wire(big))<=65536
    with process("server","nov") as p:
        raw,err=p.communicate(b"\n".join(map(wire,[hello,ready,big]))+b"\n",timeout=4)
        lines=raw.splitlines()
        assert all(len(line)<=65536 for line in lines)
        if delta>0:assert p.returncode and b"unrepresentable correlation ID" in err and len(lines)==1,err
        else:
            reply=json.loads(lines[-1])
            assert reply["id"]==ident and reply["error"]["code"]==-32603 and len(lines[-1])==65536+delta
        log("November correlated fallback",delta=delta,replyBytes=len(lines[-1]) if len(lines)==2 else 0)
big=rpc("","unimplemented",{})
big["id"]="a"*(65536-len(wire(big)))
with process("server","nov") as p:
    raw,err=p.communicate(b"\n".join(map(wire,[hello,ready,big]))+b"\n",timeout=4)
    assert p.returncode and len(raw.splitlines())==1 and b"unrepresentable correlation ID" in err
    log("November maximum input refused before output",bytes=len(wire(big)))
for value in ["omit",None,42,{},NOV,JUL]:
    params={"_meta":{**meta,prefix+"protocolVersion":value}}
    if value=="omit":del params["_meta"][prefix+"protocolVersion"]
    res=run("jul",[rpc(7,"tools/list",params)])[0]
    code=res.get("error",{}).get("code")
    assert code==(None if value==JUL else -32022 if value==NOV else -32602),res
    if code==-32022:assert res["error"]["data"]["requested"]==value
    log("July protocol version type",version=value,error=code)
for extra in [{},{"result":{}},{"error":{"code":-32602,"message":"invalid"}}]:
    msg={**ready,**extra}
    data=run("nov",[hello,msg,rpc(9,"tools/list",{})])
    assert len(data)==2
    if extra:assert data[1]["error"]["code"]==-32600
    else:assert "tools" in data[1]["result"]
    log("November transition to Active",extra=list(extra),listed=not extra)
for rid in [None,True,["not-an-id"],{},1.25]:
    with process("client","nov") as p:
        outgoing=read(p)
        assert outgoing["method"]=="initialize"
        send(p,{**rpc(1,"ping",{}),"id":rid})
        send(p,{**rpc(1,"ping",{}),"result":{}})
        send(p,rpc(outgoing["id"],"ping",{}))
        got=read(p)
        assert wire(got["id"])==wire(outgoing["id"]) and got["result"]=={}
        rejected=run("jul",[{**rpc(1,"tools/list",dict(_meta=meta)),"id":rid}])[0]
        assert "id" not in rejected and rejected["error"]["code"]==-32600
        log("invalid IDs in both directions, valid simultaneous ping",id=rid)

def product(**p):return dict(type="object",properties=p,required=list(p),additionalProperties=False)
num=dict(type="integer",minimum=-(2**53-1),maximum=2**53-1)
text=dict(type="string")
tool=dict(name="shop.quote",inputSchema=product(region=text,units=num),outputSchema=product(currency=text,cents=num))
def answer(rev,body):
    m=body["method"]
    caps=dict(tools={})
    if m=="initialize":v=dict(protocolVersion=NOV,serverInfo=info,capabilities=caps)
    elif m=="server/discover":v=dict(supportedVersions=[JUL],capabilities=caps)
    elif m=="tools/list":v=dict(tools=[tool])
    elif m=="tools/call":v=dict(content=[],structuredContent=dict(currency="PLN",cents=750))
    else:raise ValueError(m)
    if rev=="jul":
        v["resultType"]="complete"
        if m!="tools/call":v.update(ttlMs=3000,cacheScope="private")
    return dict(jsonrpc="2.0",id=body["id"],result=v)
def tag(p,f,**values):send(p,dict(exchange=f["exchange"],**values))
def packet(p,f,v):
    tag(p,f,status=200 if v else 202,headers=[],body=wire(v).decode() if v else "")
    assert read(p)=={"closed":f["exchange"]}
def data(v):return b"data: "+wire(v)+b"\n\n"
def status(p):
    _,err=p.communicate(timeout=4)
    return p.returncode,err
def stream(p,f,chunks):
    tag(p,f,status=200,headers=[],stream=True)
    for part in chunks:
        assert read(p)=={"pull":f["exchange"]}
        if part is None:tag(p,f,end=True)
        else:tag(p,f,chunk=base64.b64encode(part).decode())
    assert read(p)=={"closed":f["exchange"]}
for opening in [b": open\n\n",b"id: 1\ndata:\n\n",b"id: e\r\ndata: \r\n\r\n",b"data:\n\n"]:
    with process("http-client","nov") as p:
        for method in ["initialize","notifications/initialized","tools/list","tools/call"]:
            f=read(p)
            body=json.loads(f["body"])
            assert body["method"]==method
            if method=="notifications/initialized":packet(p,f,None)
            elif method!="tools/call":packet(p,f,answer("nov",body))
            else:stream(p,f,[bytes([b]) for b in opening]+([data(answer("nov",body))] if opening!=b"data:\n\n" else []))
        rc,err=status(p)
        if opening==b"data:\n\n":assert rc and b"SSE malformed event" in err
        else:assert rc==0,err
        log("November opening",opening=opening.decode(),exit=rc)
for split in [False,True]:
    with process("http-client","jul") as p:
        f=read(p)
        event=data(answer("jul",json.loads(f["body"])))
        comment=b": end\n\n"
        stream(p,f,[event] if split else [event+comment])
        if split:tag(p,f,chunk=base64.b64encode(comment).decode())
        for method in ["tools/list","tools/call"]:
            f=read(p)
            body=json.loads(f["body"])
            assert body["method"]==method
            packet(p,f,answer("jul",body))
        rc,err=status(p)
        assert rc==0,err
        log("identical SSE response and trailing comment",split=split,bytes=len(event+comment),exit=rc)
with process("http-client","jul") as p:
    stream(p,read(p),[b"data: {",None])
    rc,err=status(p)
    assert rc and b"SSE premature EOF" in err and b"Deadline" not in err
    log("explicit end before terminal response",exit=rc)
for variation,stop,cause in [
    ("control","tools/call",None),("bad-result-meta","tools/call",b"InvalidEnvelope"),
    ("bad-capability","server/discover",b"BadDiscovery"),("bad-refusal","tools/call",b"OutputFailure"),
    ("fractional-ttl","tools/call",None),("wrong-tool-description","tools/list",b"BadPage")]:
    with process("http-client","jul") as p:
        seen=[]
        for m in ["server/discover","tools/list","tools/call"]:
            f=read(p)
            body=json.loads(f["body"])
            seen.append(body["method"])
            assert body["method"]==m
            response=answer("jul",body)
            value=response["result"]
            if variation=="bad-result-meta" and m=="tools/call":value["_meta"]=False
            if variation=="bad-capability" and m=="server/discover":value["capabilities"]["tools"]["listChanged"]="yes"
            if variation=="bad-refusal" and m=="tools/call":value.update(isError=True,structuredContent="wrong output shape")
            if variation=="wrong-tool-description" and m=="tools/list":value["tools"]=[dict(tool,description=False)]
            if variation=="fractional-ttl" and m=="tools/list":value["ttlMs"]=500.5
            packet(p,f,response)
            if m==stop:break
        rc,err=status(p)
        if cause:assert rc and cause in err,(variation,err)
        else:assert rc==0,err
        log("July response projection",variant=variation,methods=seen,exit=rc)
if "--stdio-only" in sys.argv:sys.exit(0)
with process("http","jul") as p:
    port=read(p)
    method="notifications/example"
    for version in [None,"2025-11-25",JUL]:
        headers={"Mcp-Method":method}
        if version:headers["MCP-Protocol-Version"]=version
        code,_,data=post(port,rpc(None,method,dict(_meta=meta)),headers)
        log("July notification POST",version=version,status=code,empty=data is None)
        assert code==(202 if version==JUL else 400) and data is None
    for version in [None,"2025-11-25",JUL]:
        headers={"Mcp-Method":"tools/list"}
        if version:headers["MCP-Protocol-Version"]=version
        code,_,data=post(port,rpc(8,"tools/list",dict(_meta=meta)),headers)
        log("July ordinary POST control",version=version,status=code)
        assert code==(200 if version==JUL else 400)
    p.stdin.write(b"stop\n")
    assert p.wait(timeout=3)==0
