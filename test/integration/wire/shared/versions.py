"""Black box MCP negotiation checks using synthetic peers in disposable stores."""
import os
import json,sys,subprocess as sp,tempfile,contextlib,http.client
from pathlib import Path
if not __debug__: raise RuntimeError("Enable assertions")
queue_only = sys.argv[1] == "--queue"
target = Path(sys.argv[2] if queue_only else sys.argv[1]).resolve()
nov,jul="2025-11-25","2026-07-28"
prefix="io.modelcontextprotocol/"
version="MCP-Protocol-Version"
@contextlib.contextmanager
def peer(kind,date):
    with tempfile.TemporaryDirectory() as d:
        cmd=([os.environ["HEKATE_TRIAGE_BIN"], "peer","http",date,Path(d)/"db"] if kind=="triage"
           else [target,kind,"nov" if date==nov else "jul"])
        with sp.Popen(cmd,stdin=sp.PIPE,stdout=sp.PIPE) as p:
            try: yield int(p.stdout.readline())
            finally:
                if kind=="triage": p.terminate()
                else: p.stdin.write(b"\n");p.stdin.flush()
                p.wait(timeout=5)
def post(port,name,ident,params,headers):
    raw={"jsonrpc":"2.0","method":name,"params":params}
    if ident is not None:raw["id"]=ident
    with contextlib.closing(http.client.HTTPConnection("127.0.0.1",port,timeout=5)) as c:
        c.request("POST","/mcp",json.dumps(raw),{"Accept":"application/json, text/event-stream","Content-Type":"application/json",**headers})
        with c.getresponse() as r:
            b=r.read()
            if r.getheader("Content-Type","").startswith("text/event-stream"):
                b=next(s[5:] for s in b.splitlines() if s.startswith(b"data:"))
            packet=json.loads(b) if b else {}
            if packet:assert packet.get("id")==ident
            return r.status,r.getheader("Mcp-Session-Id"),packet
def note(**k):print(json.dumps(k),flush=True)
for kind in (["triage"] if queue_only else ["http","sse"]):
    for field in [None,nov,"no-such-version",jul]:
        with peer(kind,nov) as port:
            hello={"protocolVersion":nov,"capabilities":{},"clientInfo":{"name":"review","version":"1"}}
            status,sid,reply=post(port,"initialize",1,hello,{} if field is None else {version:field})
            expected=200 if field in (None,nov) else 400
            assert status == expected and bool(sid) == (expected == 200), (kind,field,status,sid)
            follow=[]
            if status==200:
                assert sid and reply["result"]["protocolVersion"]==nov
                active={version:nov,"Mcp-Session-Id":sid}
                ready,_,packet=post(port,"notifications/initialized",None,{},active)
                assert ready==202 and packet=={}
                for i,typ in enumerate((nov,"no-such-version",jul,nov),2):
                    code,_,r=post(port,"tools/list",i,{},dict(active,**{version:typ}))
                    if code==200:assert r["result"]["tools"]
                    follow.append(code)
                assert follow==[200,400,400,200]
            note(peer=kind,date=nov,method="initialize",header=field,status=status,expected=expected,
                 established=bool(sid),subsequentLists=follow)
    with peer(kind,jul) as port:
        for i,(body,field,exp) in enumerate([(jul,jul,(200,None)),(jul,None,(400,-32020)),(jul,nov,(400,-32020)),(nov,nov,(400,-32022)),(None,jul,(400,-32602)),(jul,jul,(200,None))],1):
            method="server/discover"; headers={"Mcp-Method":method}
            if field: headers[version]=field
            meta={prefix+"clientCapabilities":{}}
            if body is not None: meta[prefix+"protocolVersion"]=body
            status,sid,r=post(port,method,i,{"_meta":meta},headers)
            code=r.get("error",{}).get("code")
            assert not sid and (status,code)==exp,(kind,body,field,r)
            if code==-32022: assert r["error"]["data"]=={"requested":nov,"supported":[jul]}
            if status==200: assert r["result"]["supportedVersions"]==[jul] and r["result"]["resultType"]=="complete"
            note(peer=kind,date=jul,method=method,header=field,body=body,status=status,expected=exp[0],error=code)

