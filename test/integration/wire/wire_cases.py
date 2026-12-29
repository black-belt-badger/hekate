"""Independent protocol variations using only process and serialization helpers."""
import sys,copy

from wire_helpers import process,read,body,packet,answer,log,code,post,stop,hello,ready,NOV,JUL,meta,rpc,status,run

def client(variant,rev="jul"):
    methods=[]
    with process("http-client",rev) as p:
        while True:
            line=p.stdout.readline()
            if not line:break
            import json
            f=json.loads(line)
            req=body(f)
            m=req["method"]
            methods.append(m)
            if m=="notifications/initialized":
                packet(p,f,None)
                continue
            r=answer(rev,req)
            v=r["result"]
            if m=="tools/list":
                definition=v["tools"][0]
                if variant in ("bad-unrelated","bad-same","duplicate"):
                    other=copy.deepcopy(definition)
                    if variant=="bad-unrelated":other["name"]="other"
                    if variant!="duplicate":other["inputSchema"]["properties"]["units"]["x-mcp-header"]=""
                    v["tools"].insert(0,other)
                if variant in ("first-invalid","last-invalid","both-valid","only-invalid","bad-last","unsupported","bad-collision"):
                    other=copy.deepcopy(definition)
                    props=other["inputSchema"]["properties"]
                    props["units"]["x-mcp-header"]=""
                    if variant=="unsupported":
                        v["tools"]=[dict(definition,inputSchema={"oneOf":[]})]
                    elif variant=="only-invalid":v["tools"]=[other]
                    elif variant=="bad-last":v["tools"].append(other)
                    elif variant=="bad-collision":
                        props["region"]["x-mcp-header"]="Region"
                        props["units"]["x-mcp-header"]="region"
                        v["tools"].append(other)
                    else:
                        first=methods.count(m)==1
                        if first:v["nextCursor"]="page-two"
                        else:assert req["params"]["cursor"]=="page-two"
                        if (variant=="first-invalid" and first) or (variant=="last-invalid" and not first):v["tools"]=[other]
                if variant=="private-key":
                    other=dict(definition,name="other",_meta={"example.org/offerRevision":17})
                    v["tools"].append(other)
                if variant=="other-key":
                    other=dict(definition,name="other",_meta={"example.org/contractRevision":17})
                    v["tools"].append(other)
                if variant=="nov-null":v["resultType"]=None
                if variant=="nov-complete":v["resultType"]="complete"
                if variant=="nov-other":v["resultType"]="other"
            if m=="tools/call":
                if variant=="question":v.update(inputRequests={},requestState="unrelated")
                if variant=="nov-state":v.update(requestState="future")
                if variant=="null-complete":v.update(resultType=None)
                if variant=="bad-annotations":v.update(content=[dict(type="text",text="ok",annotations=dict(lastModified="yesterday"))])
            packet(p,f,r)
        rc=p.wait(timeout=4)
        err=p.stderr.read().decode()
        observed=next((x for x in ["Ambiguous","UnsupportedSchema","BadPage","InvalidEnvelope","accepted","BadContent"] if x in err),err[-90:])
        log("response",revision=rev,variant=variant,seen=methods,outcome=observed,exit=rc)
        expected={"only-invalid":"UnsupportedSchema","unsupported":"UnsupportedSchema","both-valid":"Ambiguous","duplicate":"Ambiguous","nov-null":"InvalidEnvelope","nov-other":"InvalidEnvelope","null-complete":"InvalidEnvelope"}.get(variant,"accepted")
        if variant=="nov-null":assert observed=="InvalidEnvelope","reject November explicit null"
        assert observed==expected and (rc==0)==(expected=="accepted"),(variant,observed,err)
for v in ["first-invalid","last-invalid","both-valid","only-invalid","bad-last","unsupported","bad-collision","normal","bad-unrelated","bad-same","duplicate","private-key","other-key","null-complete","question","bad-annotations"]:client(v)
for v in ["normal","nov-null","nov-complete","nov-other","nov-state"]:client(v,"nov")

def call(i,**kw):
    return rpc(i,"tools/call",dict(name="shop.quote",arguments=dict(region="north",units=3),**kw))
for rev in ["nov","jul"]:
    for variant,addition in [("plain",{}),("state",dict(requestState="unused")),("null-state",dict(requestState=None)),("inputs",dict(inputResponses=True))]:
        request=call(3,**addition)
        if rev=="jul":request["params"]["_meta"]=meta
        replies=run(rev,([hello,ready] if rev=="nov" else [])+[request])
        reply=replies[-1]
        decision=code(reply) or ("refused" if reply["result"].get("isError") else "accepted")
        log("call params",revision=rev,variant=variant,decision=decision)
        assert decision==({"plain":"accepted","null-state":-32602,"inputs":-32602,"state":"refused" if rev=="jul" else -32602}[variant])
with process("http","nov") as p:
    port=read(p)
    bad, _, error = post(port, hello, {"Mcp-Session-Id": "one", "mcp-session-id": "two"})
    assert bad == 400 and code(error) == -32602
    s,hs,_=post(port,hello,{})
    assert s==200
    headers={"MCP-Protocol-Version":NOV,"Mcp-Session-Id":hs["mcp-session-id"]}
    from concurrent.futures import ThreadPoolExecutor
    with ThreadPoolExecutor(max_workers=2) as workers:
        replies = list(workers.map(lambda _: post(port, ready, headers)[0], range(2)))
    assert sorted(replies) == [202, 409]
    for variant,fields,expected in [("active",headers,(200,-32601)),("fresh",{},(409,-32600))]:
        init_id,listing_id="init-"+variant,"list-"+variant
        status_code,hs,reply=post(port,rpc(init_id,"initialize",hello["params"]),fields)
        assert (status_code,code(reply))==expected and reply["id"]==init_id
        assert "result" not in reply and "mcp-session-id" not in hs
        live,_,listing=post(port,rpc(listing_id,"tools/list",{}),headers)
        assert live==200 and listing["id"]==listing_id and listing["result"]["tools"]
        log("November reinitialization",variant=variant,http=status_code,error=code(reply),listing=live)
    for name in ["valid","absent","unknown"]:
        h=dict(headers)
        if name=="absent":del h["Mcp-Session-Id"]
        if name=="unknown":h["Mcp-Session-Id"]="retired-fixture"
        a,_,_=post(port,rpc("route-"+name,"tools/list",{}),h)
        b,_,msg=post(port,rpc(None,"notifications/example",{}),h)
        log("November routing",pairing=name,ordinary=a,notification=b)
        assert (a,b)=={"valid":(200,202),"absent":(400,400),"unknown":(404,404)}[name] and msg is None
    stop(p)
with process("http","jul") as p:
    port=read(p)
    h={"Mcp-Method":"tools/call","MCP-Protocol-Version":JUL,"Mcp-Name":"shop.quote","Mcp-Param-Region":"north"}
    for mode in ["plain","bad-info","bad-input","missing-version","misspelled","unrelated"]:
        headers=dict(h)
        m=dict(meta)
        req=call(1,_meta=m)
        if mode=="bad-info":m["io.modelcontextprotocol/clientInfo"]=True
        if mode=="bad-input":req["params"]["inputResponses"]=True
        if mode=="missing-version":del headers["MCP-Protocol-Version"]
        if mode=="misspelled":headers["Mcp-Name"]="different"
        if mode=="unrelated":headers["Mcp-Param-Different"]="new"
        status1,_,r=post(port,req,headers)
        log("July request",variant=mode,http=status1,error=code(r),price=r.get("result",{}).get("structuredContent"))
        assert (status1,code(r))==((400,-32020) if mode in ["missing-version","misspelled"] else (400,-32602) if mode in ["bad-info","bad-input"] else (200,None))
    stop(p)
