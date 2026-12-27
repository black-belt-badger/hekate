"""Independent protocol variants. Share only process, JSON and ordinary frame helpers."""
import sys,json,copy
from pathlib import Path
sys.path.insert(0,str(Path(__file__).parent/'checks'))
from wire_helpers import JUL,NOV,meta,hello,ready,read,body,packet,answer,post,stop,rpc,wire,process,code,send,log,run
def client(rev,binding,case):
    frames=[]
    with process(binding,rev) as p:
        for line in p.stdout:
            f=json.loads(line)
            req=body(f) if binding=="http-client" else f
            m=req["method"]
            frames.append(req)
            if m=="notifications/initialized":
                if binding=="http-client":packet(p,f,None)
                continue
            response=copy.deepcopy(answer(rev,req))
            val=response["result"]
            if m=="initialize" and case.startswith("tasks-"):
                val["capabilities"]["tasks"]={"requests":{"tools":{"call":{}}}}
            if m=="tools/list":
                definition=val["tools"][0]
                if case.startswith("tasks-"):
                    definition["execution"]={"taskSupport":case.split("-")[1]}
                if case=="bad-tool-meta":definition["_meta"]=False
                if case=="bad-tool-description":definition["description"]=False
                if case=="bad-tool-annotations":definition["annotations"]=False
                if case=="other-dialect":definition["inputSchema"]["$schema"]="https://example.org/future"
                if case=="constraint":definition["inputSchema"]["properties"]["region"]["minLength"]=2
                if case=="dialect":definition["inputSchema"]["$schema"]="https://json-schema.org/draft/2020-12/schema"
                if case=="title":definition["inputSchema"]["title"]="Order"
                if case=="same-description":definition["inputSchema"]["description"]="Order"
                if case=="required-order":definition["inputSchema"]["required"].reverse()
                if case=="non-object-result-meta":val["_meta"]=False
                if case=="unknown-required":
                    definition["execution"]={"taskSupport":"required"}
            if m=="tools/call":
                if case=="tasks-required" and rev=="nov" and "task" not in req["params"]:
                    response={"jsonrpc":"2.0","id":req["id"],"error":{"code":-32601,"message":"Task required"}}
                if case=="future-task-result":val["resultType"]="task"
                if case=="negative-meta":val["content"]=[{"type":"text","text":"ok","_meta":False}]
                if case=="body-null":val["structuredContent"]=None
            if binding=="client":send(p,response)
            else:packet(p,f,response)
        err=p.stderr.read().decode()
        rc=p.wait(timeout=4)
        label=next((x for x in ["TaskRequired","PeerError","Ambiguous","UnsupportedSchema","SchemaMismatch","BadPage","InvalidEnvelope","accepted","BadContent","OutputFailure"] if x in err),err[-100:])
        calls=[x for x in frames if x["method"]=="tools/call"]
        log("client",rev=rev,binding=binding,variant=case,seen=[x["method"] for x in frames],outcome=label,rc=rc,params=calls[-1]["params"] if calls else None)
        expected={"bad-tool-description":"BadPage","bad-tool-meta":"BadPage","bad-tool-annotations":"BadPage",
          "non-object-result-meta":"InvalidEnvelope","negative-meta":"BadContent","body-null":"OutputFailure",
          "other-dialect":"UnsupportedSchema","constraint":"UnsupportedSchema","future-task-result":"InvalidEnvelope"}.get(case,"accepted")
        if rev=="nov" and case=="tasks-required": expected="TaskRequired"
        assert label==expected,(rev,case,label,expected,err[-200:])
        assert len(calls)==int(expected=="accepted" or case in ["future-task-result","negative-meta","body-null"])
        assert bool(rc)==(label!="accepted")
for rev in ["nov","jul"]:
    for binding in ["client","http-client"]:
        for case in ["plain","tasks-forbidden","tasks-optional","tasks-required","unknown-required","other-dialect","constraint","dialect","title","same-description","required-order","non-object-result-meta","bad-tool-meta","bad-tool-description","bad-tool-annotations","future-task-result","negative-meta","body-null"]:
            client(rev,binding,case)
def query(i,rev,kind):
    params=dict(name="shop.quote",arguments=dict(region="north",units=3))
    if rev=="jul":params["_meta"]=copy.deepcopy(meta)
    if kind=="wants-task":params["task"]={"ttl":5000}
    if kind=="bad-task":params["task"]=True
    if kind=="bad-arguments":params["arguments"]={"region":"north","units":True}
    if kind=="bad-params":params=False
    if kind=="bad-caps":params["_meta"]={"io.modelcontextprotocol/protocolVersion":JUL}
    if kind=="bad-extension":params["_meta"]["io.modelcontextprotocol/clientCapabilities"]={"extensions":{"noslash":{}}}
    if kind=="wrong-date":params["_meta"]["io.modelcontextprotocol/protocolVersion"]="2099-01-01"
    return rpc(i,"tools/call",params)
def expected_error(rev,k):
    if rev=="nov" and k in {"wants-task","bad-task"}: return -32601
    return {"wrong-date":-32022,"bad-params":-32602,"bad-caps":-32602}.get(k)
def check_reply(rev,k,r):
    assert r.get("error",{}).get("code")==expected_error(rev,k),(rev,k,r)
    if "result" in r: assert r["result"].get("isError",False)==(k=="bad-arguments")
for rev in ["nov","jul"]:
    cases=["ordinary","wants-task","bad-task","bad-arguments","bad-params"]+(["bad-caps","bad-extension","wrong-date"] if rev=="jul" else [])
    for kind in cases:
        q=query(3,rev,kind)
        out=run(rev,([hello,ready] if rev=="nov" else [])+[q])
        check_reply(rev,kind,out[-1])
        log("stdio",rev=rev,variant=kind,reply=out[-1])
    with process("http",rev) as p:
        port=read(p)
        if rev=="nov":
            status,headers,_=post(port,hello,{})
            hs={"MCP-Protocol-Version":NOV,"Mcp-Session-Id":headers["mcp-session-id"]}
            assert post(port,ready,hs)[0]==202
        for i,kind in enumerate(cases,3):
            q=query(i,rev,kind)
            if rev=="jul":
                hs={"Mcp-Method":"tools/call","MCP-Protocol-Version":"2099-01-01" if kind=="wrong-date" else JUL,"Mcp-Name":"shop.quote","Mcp-Param-Region":"north"}
            status,_,r=post(port,q,hs)
            check_reply(rev,kind,r)
            log("http",rev=rev,variant=kind,status=status,reply=r)
        stop(p)

# Vary the number of already admitted slow requests around the eight slots.
for rev in ["nov","jul"]:
  for count in (7,8,9):
    for kind in ["ordinary","bad-params"]+(["bad-caps","wrong-date"] if rev=="jul" else ["wants-task"]):
        batch=[query(i,rev,"ordinary") for i in range(10,10+count)]
        for q in batch:q["params"]["arguments"]["region"]="slow"
        batch.append(query(99,rev,kind))
        results=run(rev,([hello,ready] if rev=="nov" else [])+batch)
        r,=[x for x in results if x["id"]==99]
        admitted=sum("result" in x and 10<=x["id"]<99 for x in results)
        assert admitted==min(count,8)
        want=expected_error(rev,kind)
        if count>=8 and want is None: want=1001
        assert r.get("error",{}).get("code")==want,(rev,kind,count,r)
        log("capacity",rev=rev,variant=kind,load=count,reply=r,priorSuccess=admitted)
