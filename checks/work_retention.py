"""Dated peer corpus. New message variants, existing process/framing helpers."""
from pathlib import Path
import copy,json,sys,subprocess,http.client
sys.path.insert(0,str(Path(__file__).parent))
from wire_helpers import NOV,JUL,process,stop,send,read,body,packet,answer,wire,rpc,hello,ready,meta,log as emit,post
def log(case,**r):
    emit(case,**r)
    k=r["variant"]
    nov=r.get("rev")=="nov"
    if case=="correlation":
        assert r["id"]=={"no-method":4,"bad-params":"readable"}.get(k,"omitted"),r
        assert r["error"]=={"parse":-32700,"bad-params":-32602}.get(k,-32600),r
    elif case=="catalogue":
        want={"meta":"BadPage","extra-constraint":"UnsupportedSchema","dialect":"UnsupportedSchema",
              "schema-missing":"SchemaMismatch","absent-args":"SchemaMismatch","bad-output":"OutputFailure",
              "error-empty":"Refused","error-bad":"OutputFailure","mixed":"InvalidEnvelope" if nov else "NeedsInput",
              "null-result-type":"InvalidEnvelope"}
        if nov:want.update({"task-required":"TaskRequired","task-invalid":"BadPage","task-unknown":"BadPage"})
        expected=want.get(k,"accepted")
        assert r["outcome"]==expected,r
        assert r["methods"].count("tools/call")==int(expected not in ("BadPage","TaskRequired","UnsupportedSchema","SchemaMismatch")),r
    elif case=="display":
        assert r["rc"]==0 and r["methods"].count("tools/call")==1,r
    elif case=="july-headers":
        ok=k in ("valid","extension")
        assert r["status"]==(200 if ok else 400),r
        assert r["error"]==(None if ok else {"missing-caps":-32602,"wrong-version":-32022}.get(k,-32020)),r
    else: raise AssertionError(case)

def response_shape(result):
    return {"error":result.get("error",{}).get("code"),"id":result.get("id","omitted"),"isError":result.get("result",{}).get("isError",False)}
def invalid(rev,binding):
    messages=[("parse",b"{"),("no-method",wire(dict(jsonrpc="2.0",id=4))),
              ("null",wire(dict(jsonrpc="2.0",method="tools/list",id=None))),
              ("wrong-id-type",wire(dict(jsonrpc="2.0",method="tools/list",id=True))),
              ("bad-params",wire(rpc("readable","tools/list",False)))]
    with process(binding,rev) as p:
        if binding=="http":port=read(p)
        for k,b in messages:
            status=None
            if binding=="http":
                c=http.client.HTTPConnection("127.0.0.1",port,timeout=4)
                c.request("POST","/mcp",b,{"Content-Type":"application/json","Accept":"application/json, text/event-stream","Mcp-Method":"tools/list","MCP-Protocol-Version":NOV if rev=="nov" else JUL})
                rr=c.getresponse()
                status=rr.status
                response=json.loads(rr.read())
                c.close()
            else:
                p.stdin.write(b+b"\n");p.stdin.flush()
                response=read(p)
            log("correlation",rev=rev,binding=binding,variant=k,status=status,**response_shape(response))
        if binding=="http":stop(p)
        else:
            p.stdin.close()
            assert p.wait(timeout=4)==0
def client(rev,binding,k):
    with process(binding,rev) as p:
        frames=[]
        for line in p.stdout:
            f=json.loads(line)
            req=body(f) if binding=="http-client" else f
            m=req["method"]
            frames.append(m)
            if m=="notifications/initialized":
                if binding=="http-client":packet(p,f,None)
                continue
            response=copy.deepcopy(answer(rev,req))
            val=response["result"]
            if m=="initialize" and k.startswith("task-"):
                val["capabilities"]["tasks"]={"requests":{"tools":{"call":{}}}}
            if m=="tools/list":
                t=val["tools"][0]
                if k=="task-required": t["execution"]={"taskSupport":"required"}
                if k=="task-unknown": t["execution"]={"taskSupport":"future"}
                if k=="task-invalid": t["execution"]=False
                if k=="meta": t["_meta"]=False
                if k=="annotation":t["annotations"]={"readOnlyHint":"sometimes"}
                if k=="extra-constraint":t["inputSchema"]["properties"]["units"]["multipleOf"]=1
                if k=="valid-title":t["outputSchema"]["properties"]["currency"]["title"]="currency"
                if k=="default-uri":t["outputSchema"]["$schema"]="https://json-schema.org/draft/2020-12/schema"
                if k=="dialect":t["outputSchema"]["$schema"]="https://example.com/dialect"
                if k=="schema-missing":t.pop("outputSchema")
                if k=="absent-args":t["inputSchema"].pop("required")
            if m=="tools/call":
                if k=="bad-output": val["structuredContent"]["cents"]="750"
                if k=="error-empty":val.pop("structuredContent");val["isError"]=True
                if k=="error-bad":val["structuredContent"]=None;val["isError"]=True
                if k=="mixed":val.update(resultType="input_required",requestState="one",isError=True)
                if k=="null-result-type":val["resultType"]=None
            if binding=="client":send(p,response)
            else:packet(p,f,response)
        err=p.stderr.read().decode()
        rc=p.wait(timeout=4)
        label=next((x for x in ["TaskRequired","PeerError","Ambiguous","UnsupportedSchema","SchemaMismatch","BadPage","InvalidEnvelope","accepted","BadContent","OutputFailure","Refused","NeedsInput"] if x in err),err[-100:])
        log("catalogue",rev=rev,binding=binding,variant=k,methods=frames,outcome=label,rc=rc)
def display(rev,k):
    p=subprocess.Popen([str(Path(sys.argv[1]).resolve().parent/"Buyer"),"display-"+rev],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,bufsize=0)
    with p:
        methods=[]
        for line in p.stdout:
            q=json.loads(line)
            methods.append(q["method"])
            if "id" not in q:continue
            v=copy.deepcopy(answer(rev,q))
            result=v["result"]
            if q["method"]=="tools/list":
                shape={"type":"object","additionalProperties":False}
                tool={"name":"shop.hours","description":"Opening hours","inputSchema":shape}
                if k=="open-empty":shape.pop("additionalProperties")
                if k=="title":shape["title"]="Hours"
                if k=="typed":tool["outputSchema"]={"type":"object","properties":{"hours":{"type":"string"}},"required":["hours"],"additionalProperties":False}
                if k=="scalar":tool["outputSchema"]={"type":"string"}
                result["tools"]=[tool]
            if q["method"]=="tools/call":
                result["content"]=[{"type":"text","text":"open 9–5"}]
                if k=="bad-extra":result["structuredContent"]=False
                elif k=="typed":result["structuredContent"]={"hours":"open 9–5"}
                elif k=="scalar":result["structuredContent"]="open 9–5"
                else:result.pop("structuredContent")
            send(p,v)
        err=p.stderr.read().decode()
        rc=p.wait(timeout=4)
        log("display",rev=rev,variant=k,methods=methods,rc=rc,diagnosis=err.strip()[:160])
def headers():
  with process("http","jul") as p:
    port=read(p)
    for i,k in enumerate(["valid","no-version","wrong-name","missing-mirror","wrong-mirror","missing-caps","extension","wrong-version"],1):
        ps={"name":"shop.quote","arguments":{"region":"north","units":3},"_meta":copy.deepcopy(meta)}
        hs={"Mcp-Method":"tools/call","MCP-Protocol-Version":JUL,"Mcp-Name":"shop.quote","Mcp-Param-Region":"north"}
        if k=="no-version":hs.pop("MCP-Protocol-Version")
        if k=="wrong-name":hs["Mcp-Name"]="other"
        if k=="missing-mirror":hs.pop("Mcp-Param-Region")
        if k=="wrong-mirror":hs["Mcp-Param-Region"]="south"
        if k=="missing-caps":ps["_meta"].pop("io.modelcontextprotocol/clientCapabilities")
        if k=="extension":ps["_meta"]["io.modelcontextprotocol/clientCapabilities"]={"extensions":{"noslash":{}}}
        if k=="wrong-version":ps["_meta"]["io.modelcontextprotocol/protocolVersion"]=hs["MCP-Protocol-Version"]="2099-01-01"
        status,_,r=post(port,rpc(i,"tools/call",ps),hs)
        log("july-headers",variant=k,status=status,**response_shape(r))
    stop(p)
for rev in ["nov","jul"]:
    for binding in ["server","http"]:invalid(rev,binding)
    for binding in ["client","http-client"]:
        for k in ["plain","task-required","task-unknown","task-invalid","meta","annotation","extra-constraint","valid-title","default-uri","dialect","schema-missing","absent-args","bad-output","error-empty","error-bad","mixed","null-result-type"]:
            client(rev,binding,k)
    for k in ["minimal","title","open-empty","typed","bad-extra"]+(["scalar"] if rev=="jul" else []):display(rev,k)
headers()
