"""Independent, local MCP interoperability cases. Use the process framing helpers."""
import copy,json,sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).parent))
from wire_helpers import JUL,NOV,meta,log,send,read,body,packet,answer,post,stop,rpc,wire,process,hello,ready,code
def client(rev,binding,kind):
    methods=[]
    with process(binding,rev) as p:
        for line in p.stdout:
            f=json.loads(line)
            req=body(f) if binding=="http-client" else f
            m=req["method"]
            methods.append(m)
            if m=="notifications/initialized":
                if binding=="http-client":packet(p,f,None)
                continue
            response=copy.deepcopy(answer(rev,req))
            val=response["result"]
            if m=="tools/list":
                definition=val["tools"][0]
                prop=definition["inputSchema"]["properties"]["units"]
                if kind=="mirror-root":definition["inputSchema"]["x-mcp-header"]="Count"
                if kind=="mirror-output":definition["outputSchema"]["x-mcp-header"]="Count"
                if kind=="mirror-output-field":definition["outputSchema"]["properties"]["currency"]["x-mcp-header"]="Currency"
                if kind=="mirror-field":prop["x-mcp-header"]="Count"
                if kind=="title":prop["title"]="Units"
                if kind=="annotated-copy":
                    other=copy.deepcopy(definition)
                    other["inputSchema"]["properties"]["units"]["examples"]=[{"x-mcp-header":""}]
                    val["tools"].append(other)
                if kind=="bad-unrelated":val["tools"].append(dict(name="other",description=False))
                if kind=="unrelated-mirror":
                    other=copy.deepcopy(definition)
                    other["name"]="other"
                    other["description"]=False
                    other["inputSchema"]["x-mcp-header"]="Unused"
                    val["tools"].append(other)
                if kind.startswith("invalid-excluded"):
                    other=copy.deepcopy(definition)
                    other["description"]=False
                    other["inputSchema"]["x-mcp-header"]="Unused"
                    first="cursor" not in req.get("params",{})
                    if kind.endswith("pages") and first:val["nextCursor"]="second"
                    if kind.endswith("pages"):val["tools"]=[other if first==("reverse" in kind) else definition]
                    elif kind.endswith("reverse"):val["tools"].insert(0,other)
                    else:val["tools"].append(other)
                if kind=="bad-candidate":definition["description"]=False
                if kind=="missing-identity":val["tools"].append(dict(description="no name"))
                if kind=="ignored-extension":val["_meta"]={"org.example/serverInfo":"old format"}
                if kind=="modern-info":val["_meta"]={"io.modelcontextprotocol/serverInfo":"old format"}
            if m=="tools/call" and kind=="modern-result":val["_meta"]={"io.modelcontextprotocol/serverInfo":False}
            if binding=="client":send(p,response)
            else:packet(p,f,response)
        err=p.stderr.read().decode()
        rc=p.wait(timeout=4)
        label=next((x for x in ["Ambiguous","UnsupportedSchema","SchemaMismatch","BadPage","InvalidEnvelope","accepted","BadContent"] if x in err),err[-100:])
        log("client",rev=rev,binding=binding,variant=kind,seen=methods,outcome=label,rc=rc)
        expected={"bad-candidate":"BadPage","missing-identity":"BadPage","title":"accepted","annotated-copy":"Ambiguous",
                  "mirror-root":"UnsupportedSchema" if binding=="http-client" and rev=="jul" else "accepted",
                  "modern-info":"InvalidEnvelope" if rev=="jul" else "accepted",
                  "modern-result":"InvalidEnvelope" if rev=="jul" else "accepted"}.get(kind,"accepted")
        assert label==expected,(rev,kind,binding,label,err)
        if kind.endswith("pages"):assert methods.count("tools/list")==2
        assert methods.count("tools/call")==int(label=="accepted" or kind=="modern-result")
        assert bool(rc)==(label!="accepted")
for rev in ["nov","jul"]:
    for binding in ["client","http-client"]:
        for kind in ["plain","mirror-root","mirror-output","mirror-output-field","mirror-field","title","modern-info","modern-result","ignored-extension"]:client(rev,binding,kind)
for kind in ["bad-unrelated","unrelated-mirror","invalid-excluded","invalid-excluded-reverse","invalid-excluded-pages","invalid-excluded-reverse-pages","bad-candidate","missing-identity","annotated-copy"]:client("jul","http-client",kind)
def call(i,rev="jul",area="north"):
    fields={"_meta":copy.deepcopy(meta)} if rev=="jul" else {}
    return rpc(i,"tools/call",dict(name="shop.quote",arguments=dict(region=area,units=3),**fields))
for rev in ["jul","nov"]:
    for kind in ["ordinary","result","error","missing-method","bad-params","wrong-version","duplicate"]:
        with process("server",rev) as p:
            if rev=="nov":
                send(p,hello)
                read(p)
                send(p,ready)
            second=call(42 if kind=="ordinary" else 41,rev)
            if kind in ["result","error"]:second[kind]={}
            if kind=="missing-method":second.pop("method")
            if kind=="wrong-version":second["jsonrpc"]="1.0"
            if kind=="bad-params":second["params"]=False
            frames=[call(41,rev,"slow"),second]
            out,err=p.communicate(b"".join(wire(x)+b"\n" for x in frames),timeout=7)
            rows=[json.loads(line) for line in out.splitlines()]
            assert len(set(x["id"] for x in rows))==len(rows),(rev,kind,rows)
            if kind=="ordinary":
                assert not p.returncode and sorted(x["id"] for x in rows)==[41,42]
            else:
                assert p.returncode and b"duplicate active ID" in err,(rev,kind,err)
            log("overlap",rev=rev,variant=kind,replies=[[x.get("id"),code(x)] for x in rows],rc=p.returncode)
with process("http","jul") as p:
    port=read(p)
    for i,kind in enumerate(["normal","progress-string","progress-number","bad-progress","missing-name","missing-name-header","missing-uri","bad-prompt","bad-name","unknown","missing-value","unrelated-header","list-extra-name","unknown-rev","notify-unknown-rev"],1):
        q=call(i)
        hs={"Mcp-Method":"tools/call","MCP-Protocol-Version":JUL,"Mcp-Name":"shop.quote","Mcp-Param-Region":"north"}
        if kind.startswith("progress") or kind=="bad-progress":
            q["params"]["_meta"]["progressToken"]={"progress-string":"p1","progress-number":1,"bad-progress":False}[kind]
        if kind=="missing-name":del q["params"]["name"]
        if kind=="missing-name-header":del hs["Mcp-Name"]
        if kind=="missing-uri":
            hs["Mcp-Method"]="resources/read"
            q=rpc(i,"resources/read",dict(_meta=meta))
        if kind=="bad-prompt":
            hs["Mcp-Method"]="prompts/get"
            q=rpc(i,"prompts/get",dict(_meta=meta,name=False))
        if kind=="bad-name":q["params"]["name"]=False
        if kind=="unknown":hs["Mcp-Name"]=q["params"]["name"]="other"
        if kind=="missing-value":del q["params"]["arguments"]["region"]
        if kind=="unrelated-header":hs["Mcp-Param-Other"]="other"
        if kind=="list-extra-name":
            hs["Mcp-Method"]="tools/list"
            q=rpc(i,"tools/list",dict(_meta=meta))
        if kind=="notify-unknown-rev":
            hs["Mcp-Method"]="notifications/example"
            q=rpc(None,"notifications/example",dict(_meta=copy.deepcopy(meta)))
        if kind.endswith("unknown-rev"):
            hs["MCP-Protocol-Version"]=q["params"]["_meta"]["io.modelcontextprotocol/protocolVersion"]="2099-01-01"
        status,_,r=post(port,q,hs)
        expected={"normal":(200,None),"progress-string":(200,None),"progress-number":(200,None),
                  "unrelated-header":(200,None),"list-extra-name":(200,None),"bad-progress":(400,-32602),
                  "unknown":(400,-32602),"unknown-rev":(400,-32022),"notify-unknown-rev":(400,None)}.get(kind,(400,-32020))
        assert (status,code(r) if r else None)==expected,(kind,r)
        log("warp",variant=kind,status=status,error=code(r) if r else None)
    stop(p)
