"""Run against the seventh host. Basic peer scaffolding from checks/sixth.py."""
import contextlib,subprocess,json,base64,http.client,sys,time,select
from pathlib import Path
peer=Path(sys.argv[1] if len(sys.argv)>1 else 'build/peer').resolve()
NOV,JUL="2025-11-25","2026-07-28"
prefix="io.modelcontextprotocol/"
meta={prefix+"protocolVersion":JUL,prefix+"clientCapabilities":{}}
info=dict(name="review",version="7")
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

def body(f):return json.loads(f['body'])
def code(r):return r.get("error",{}).get("code")
def stop(p):
    p.stdin.write(b"stop\n")
    assert p.wait(timeout=4)==0

def check_client(rev,change,at,expected=None):
    methods=(["server/discover"] if rev=="jul" else ["initialize","notifications/initialized"])+["tools/list","tools/call"]
    seen=[]
    with process("http-client",rev) as p:
        for m in methods:
            f=read(p)
            req=body(f)
            assert m==req["method"]
            seen.append(m)
            if m=="notifications/initialized":
                packet(p,f,None)
                continue
            response=answer(rev,req)
            v=response["result"]
            if m==at:
                if change=="missing":v.pop("resultType",None)
                if change=="unknown":v["resultType"]="unrecognized"
                if change=="null":v["resultType"]=None
                if change=="instructions":v["instructions"]=True
                if change=="valid-info":v["_meta"]={prefix+"serverInfo":info}
                if change=="valid-instructions":v["instructions"]="Read terms"
                if change=="extension":v["_meta"]={"example.org/other":False}
                if change=="info":v["_meta"]={prefix+"serverInfo":False}
                if change=="public":v["cacheScope"]="public"
            packet(p,f,response)
            if expected and m==at:break
        rc,err=status(p)
        log("response projection",revision=rev,variant=change,at=at,seen=seen,exit=rc)
        assert ((rc!=0 and expected.encode() in err) if expected else rc==0),f"{change} at {at}: {err}"

def pipes():
    for method in ["server/discover","tools/list","tools/call"]:
        check_client("jul","missing",method)
        for variation in ["null","unknown"]:check_client("jul",variation,method,"InvalidEnvelope")
    for at in ["initialize","tools/list","tools/call"]:
        check_client("nov","unknown",at,"InvalidEnvelope")
        check_client("nov","missing",at)
    for at in ["server/discover","tools/list","tools/call"]:
        check_client("jul","info",at,"InvalidEnvelope")
        check_client("jul","valid-info",at)
        check_client("jul","extension",at)
    for at in ["server/discover","tools/list"]:check_client("jul","public",at)
    check_client("jul","instructions","server/discover","BadDiscovery")
    check_client("jul","valid-instructions","server/discover")
    # November ping is legal between initialize and initialized.
    replies=run("nov",[hello,dict(jsonrpc="2.0",id=2,method="ping"),ready,dict(jsonrpc="2.0",id=3,method="ping")])
    assert len(replies)==3 and replies[1]["result"]=={} and replies[2]["result"]=={}
    log("November ping",before=code(replies[1]),after=replies[2]["result"])
    with process("client","nov") as p:
        initial=read(p)
        assert initial["method"]=="initialize"
        send(p,rpc(98,"ping",["wrong shape"]))
        send(p,rpc(initial["id"],"ping",{}))
        a=read(p)
        assert a==dict(jsonrpc="2.0",id=initial["id"],result={})
        log("bad reverse ping ignored",response=a)
    # Compare one valid size, exact maximum and an ordinary retry.
    base=run("nov",[hello])[0]
    exact=65536-len(wire(base))+len(wire(hello))
    for size in [64000,exact,exact+1,65536]:
        msg=dict(hello,id="")
        msg["id"]="a"*(size-len(wire(msg)))
        replies=run("nov",[msg,hello])
        assert len(wire(msg))==size
        log("November initialize fallback stdio",size=size,first=code(replies[0]),second=code(replies[1]))
        assert code(replies[0])==(-32603 if size>exact else None) and code(replies[1])==(None if size>exact else -32600)
    # Nonempty comments followed by one complete terminal reply. All test bytes
    # identical for both runs. Only the last packet boundary moves.
    for joined,delta,ending,bom in [(j,d,c,b) for j in [False,True] for d in [-1,0,1] for c in [b'\n',b'\r',b'\r\n'] for b in [b'',b'\xef\xbb\xbf']]:
        with process("http-client","jul") as p:
            f=read(p)
            reply=data(answer("jul",body(f)))
            reply=reply.replace(b"\n",ending)
            # A lone CR already terminates the event. The optional LF is trailing.
            budget=4*65536+delta+int(ending==b"\r\n")
            prefixbytes=budget-len(reply)-len(bom)
            k=prefixbytes//5
            parts=[b":"+b"x"*(k-2)+b"\n"]*4
            parts+=[b":"+b"x"*(prefixbytes-4*k-2)+b"\n"]
            parts[0]=bom+parts[0]
            suffix=b": end\n\n"
            assert len(b"".join(parts)+reply)==budget
            tag(p,f,status=200,headers=[],stream=True)
            for blob in parts+[reply+suffix if joined else reply]:
                assert read(p)==dict(pull=f["exchange"])
                tag(p,f,chunk=base64.b64encode(blob).decode())
            assert read(p)==dict(closed=f["exchange"])
            if delta<=0:
                if not joined:tag(p,f,chunk=base64.b64encode(suffix).decode())
                for m in ["tools/list","tools/call"]:
                    f=read(p)
                    assert body(f)["method"]==m
                    packet(p,f,answer("jul",body(f)))
            rc,err=status(p)
            assert (rc and b"SSE stream budget" in err) if delta>0 else not rc,err
            log("same terminal bytes at stream cap",joined=joined,ending=ending.decode(),bom=bool(bom),throughReply=budget,total=budget+len(suffix),exit=rc)

def warp():
    with process("http","nov") as p:
        port=read(p)
        msg=dict(hello,id="")
        msg["id"]="a"*(65536-len(wire(msg)))
        status1,hs,first=post(port,msg,{})
        status2,_,second=post(port,hello,{})
        log("November initialize fallback HTTP",first=status1,fault=code(first),sessionHeader="mcp-session-id" in hs,retry=status2,error=code(second))
        assert status1==500 and code(first)==-32603 and "mcp-session-id" not in hs and status2==200 and "result" in second
        stop(p)
    with process("http","nov") as p:
        port=read(p)
        status1,hs,_=post(port,hello,{})
        headers={"Mcp-Session-Id":hs["mcp-session-id"],"MCP-Protocol-Version":NOV}
        denied,_,empty=post(port,ready,{**headers,"MCP-Protocol-Version":JUL})
        assert denied==400 and empty is None
        assert status1==200 and post(port,ready,headers)[0]==202
        for version in [NOV,JUL]:
            h={**headers,"MCP-Protocol-Version":version}
            a,_,_=post(port,rpc(3,"tools/list",{}),h)
            b,_,data=post(port,rpc(None,"notifications/example",{}),h)
            log("November header enforcement",version=version,normal=a,notification=b)
            assert a==(200 if version==NOV else 400) and b==(202 if version==NOV else 400) and data is None
        stop(p)
    with process("http","jul") as p:
        port=read(p)
        for version in [JUL,NOV]:
            h={"Mcp-Method":"notifications/example","MCP-Protocol-Version":JUL}
            msg=rpc(None,"notifications/example",dict(_meta={**meta,prefix+"protocolVersion":version}))
            s,_,r=post(port,msg,h)
            log("July notification body",version=version,status=s)
            assert s==(202 if version==JUL else 400) and r is None,"notification body version"
        stop(p)
if __name__=="__main__":
    pipes()
    if "--stdio-only" not in sys.argv:warp()
