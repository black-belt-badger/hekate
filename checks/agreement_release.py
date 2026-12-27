"""Independent request variations. Use the same framing helpers and the packaged peer."""
import json,sys,copy
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent))
from wire_helpers import process,wire,read,body,packet,answer,log,code,post,stop,hello,ready,NOV,JUL,meta,rpc,send
def call(i,name="shop.quote",area="north",extra=None):
    return rpc(i,"tools/call",dict(name=name,arguments=dict(region=area,units=3),**(extra or {})))
def ask(rev,kind,stdio=False):
    methods=[]
    page=0
    with process("client" if stdio else "http-client",rev) as p:
        while True:
            line=p.stdout.readline()
            if not line:break
            frame=json.loads(line)
            query=frame if stdio else body(frame)
            method=query["method"]
            methods.append(method)
            if method=="notifications/initialized":
                if not stdio:packet(p,frame,None)
                continue
            reply=answer(rev,query)
            val=reply["result"]
            if method=="tools/list":
                page+=1
                definition=copy.deepcopy(val["tools"][0])
                val["tools"]=[definition]
                if kind.startswith("duplicate-"):
                    other=copy.deepcopy(definition)
                    schema=other["inputSchema"]
                    unit=schema["properties"]["units"]
                    if kind!="duplicate-valid":unit["x-mcp-header"]=""
                    if kind=="duplicate-title":schema["title"]="Quote"
                    if kind=="duplicate-composed":
                        del unit["x-mcp-header"]
                        schema["allOf"]=[{"properties":{"units":dict(unit,**{"x-mcp-header":"Count"})}}]
                    if kind=="duplicate-annotated":unit["title"]="Count"
                    if kind=="duplicate-ref":schema["$ref"]="#/$defs/other";unit.pop("x-mcp-header",None)
                    if kind in ["duplicate-pages","duplicate-reverse-pages","duplicate-eligible-pages"]:
                        if kind=="duplicate-eligible-pages":other=definition
                        val["tools"]=[other if (page==1)==(kind=="duplicate-reverse-pages") else definition]
                        if page==1:val["nextCursor"]="page-two"
                    elif kind=="duplicate-first":val["tools"].insert(0,other)
                    else:val["tools"].append(other)
                if kind=="title":definition["inputSchema"]["title"]="Quote"
                if kind=="pricing":definition["_meta"]={"example.org/terms":dict(unit="piece",minorUnits=250,revision="1",currency="PLN")}
                if kind=="unknown":definition["_meta"]={"example.org/unrelated":False}
                if kind=="unsupported-mirror":definition["inputSchema"]["properties"]["units"]["x-mcp-header"]=""
            if method=="tools/call":
                if kind=="completion-state":val.update(requestState="opaque",inputRequests={"field":{}})
                if kind=="unsolicited-log":val.update(_meta={"io.modelcontextprotocol/logLevel":True})
                if kind=="bad-time":val.update(content=[dict(type="text",text="hello",annotations=dict(lastModified="yesterday"))])
            if stdio:send(p,reply)
            else:packet(p,frame,reply)
        rc=p.wait(timeout=4)
        err=p.stderr.read().decode()
        result=next((x for x in ["Ambiguous","UnsupportedSchema","SchemaMismatch","BadPage","InvalidEnvelope","accepted","BadContent"] if x in err),err[-100:])
        log("client",transport="stdio" if stdio else "http",revision=rev,variant=kind,seen=methods,outcome=result,exit=rc)
        expected={"duplicate-valid":"Ambiguous","duplicate-eligible-pages":"Ambiguous","duplicate-ref":"UnsupportedSchema",
                  "title":"accepted","unsupported-mirror":"UnsupportedSchema" if rev=="jul" and not stdio else "accepted",
                  "completion-state":"accepted","bad-time":"accepted"}.get(kind,"accepted")
        assert result==expected,(kind,result,expected)
        assert bool(rc)==(result!="accepted")
for v in ["normal","duplicate-valid","duplicate-first","duplicate-pages","duplicate-reverse-pages","duplicate-eligible-pages","duplicate-ref","duplicate-bad","duplicate-title","duplicate-annotated","duplicate-composed","title","pricing","unknown","unsupported-mirror","completion-state","bad-time"]:ask("jul",v)
for v in ["normal","pricing","unknown","unsupported-mirror","bad-time"]:ask("nov",v)

for rev in ("jul","nov"):
    for v in ("normal","pricing","unknown","unsupported-mirror"):ask(rev,v,True)
with process("http","nov") as p:
    port=read(p)
    status,headers,_=post(port,hello,{})
    assert status==200
    h={"MCP-Protocol-Version":NOV,"Mcp-Session-Id":headers["mcp-session-id"]}
    for stage in ["starting","active"]:
        for name,req in [("list",rpc(10 if stage=="starting" else 11,"tools/list",{})),("notify",rpc(None,"notifications/example",{})),("ping",rpc(20 if stage=="starting" else 21,"ping",{}))]:
            status,_,r=post(port,req,h)
            log("pairing",stage=stage,kind=name,http=status,body=None if r is None else code(r) or "result")
            assert status==(409 if stage=="starting" and name!="ping" else 202 if name=="notify" else 200)
            if name=="notify":assert r is None
        if stage=="starting":
            status,_,r=post(port,ready,h)
            log("readiness",http=status)
            assert status==202
    stop(p)
with process("http","jul") as p:
    port=read(p)
    for i,case in enumerate(["normal","unknown-omitted","unknown-supplied","unknown-other","missing-name","no-mirror","bad-log-level","valid-log-level","bad-progress","bad-sampling","unrelated","wrong-region"],1):
        m=meta.copy()
        name="shop.missing" if case.startswith("unknown") else "shop.quote"
        h={"Mcp-Method":"tools/call","MCP-Protocol-Version":JUL,"Mcp-Name":name,"Mcp-Param-Region":"north"}
        if case in ["unknown-omitted","no-mirror"]:del h["Mcp-Param-Region"]
        if case in ["unknown-other","wrong-region"]:h["Mcp-Param-Region"]="south"
        if case=="missing-name":del h["Mcp-Name"]
        if case=="bad-log-level":m["io.modelcontextprotocol/logLevel"]=True
        if case=="valid-log-level":m["io.modelcontextprotocol/logLevel"]="warning"
        if case=="bad-progress":m["progressToken"]={}
        if case=="bad-sampling":m["io.modelcontextprotocol/clientCapabilities"]={"sampling":False}
        if case=="unrelated":m["example.org/other"]=True
        status,_,r=post(port,call(i,name,extra={"_meta":m}),h)
        log("author",variant=case,http=status,error=code(r),price=r.get("result",{}).get("structuredContent"))
        if case in ["normal","valid-log-level","unrelated"]:assert status==200 and r["result"]["structuredContent"]["cents"]==750
        else:assert status==400 and code(r)==(-32020 if case in ["missing-name","no-mirror","wrong-region"] else -32602)
    stop(p)
for rev in ["nov","jul"]:
    for variant in ["ordinary","valid-cancel","bad-reason","bad-meta","bad-id","unrelated","completed"]:
        with process("server",rev) as p:
            if rev=="nov":
                send(p,hello)
                read(p)
                send(p,ready)
            extra=dict(_meta=meta) if rev=="jul" else {}
            if variant=="completed":
                send(p,rpc(14,"tools/list",extra))
                assert read(p)["id"]==14
            frames=[call(15,area="slow",extra=extra)]
            if variant!="ordinary":
                args={"requestId":15 if variant not in ("unrelated","completed") else 14}
                if variant=="bad-reason":args["reason"]=False
                if variant=="bad-id":args["requestId"]=True
                if variant=="bad-meta":args["_meta"]=12
                frames.append(rpc(None,"notifications/cancelled",args))
            frames.append(rpc(16,"tools/list",extra))
            out,err=p.communicate(b"".join(wire(f)+b"\n" for f in frames),timeout=4)
            assert not p.returncode,err
            ids=sorted(json.loads(b)["id"] for b in out.splitlines())
            log("cancellation",rev=rev,variant=variant,ids=ids)
            assert ids==([16] if variant=="valid-cancel" else [15,16])
