"""Dated peer cases, including the v13.1 declaration and response checks."""
from pathlib import Path
import copy,json,sys,subprocess
root=Path(sys.argv[1]).resolve().parent
from seventh import JUL,NOV,process,stop,send,read,body,packet,answer,wire,rpc,hello,ready,meta,log,post
if not __debug__:
    raise RuntimeError("response tests require Python assertions")

def rejects(reason, check, *args):
    """Only the intended rejection counts, after the real observation passed."""
    try:
        check(*args)
    except AssertionError as error:
        if error.args != (reason,):
            raise
        return reason
    raise AssertionError("checker accepted " + reason)

def mismatch(binding, diag):
    # The fixture emits a terminal marker only when history and outcome agree.
    expected = "Deadline" if binding == "client" else "Uncorrelated"
    markers = [line for line in diag.splitlines() if line.startswith("terminal ")]
    assert markers, "missing terminal cause"
    assert markers == ["terminal " + expected], "wrong terminal cause"
    return expected

def server_reply(rev, binding, k, i, code, status, response):
    if binding == "http":
        expected = 200
        if code == -32601 and rev == "jul":
            expected = 404
        elif code not in (None, -32601):
            expected = 400
        assert status == expected, "wrong status"
    assert isinstance(response,dict) and response.get("jsonrpc") == "2.0", "bad envelope"
    assert ("id" not in response if k=="invalid-id" else response.get("id")==i), "wrong ID"
    assert "result" in response or "error" in response, "missing result or error"
    assert not ("result" in response and "error" in response), "mixed result and error"
    if code is not None:
        error = response.get("error")
        assert isinstance(error,dict) and error.get("code")==code, "wrong error"
        assert isinstance(error.get("message"),str), "missing error message"
        return
    value = response.get("result")
    assert isinstance(value,dict), "missing success"
    if rev == "jul":
        assert value.get("resultType")=="complete", "wrong discriminator"
    if k == "follow":
        assert value.get("isError") is True, "missing tool refusal"
        assert value.get("content")==[{"type":"text","text":"Expired or mismatched step"}], "wrong refusal"
        assert "structuredContent" not in value, "unexpected refusal amount"
        return
    money = {"currency":"PLN","cents":750}
    assert value.get("isError",False) is False, "unexpected tool refusal"
    assert value.get("structuredContent")==money, "wrong amount"
    blocks = value.get("content")
    assert isinstance(blocks,list) and len(blocks)==1 and blocks[0].get("type")=="text", "wrong content"
    assert json.loads(blocks[0]["text"])==money, "wrong text amount"

def client(rev,binding,k):
    with process(binding,rev) as p:
        methods=[]
        cancellations=[]
        call_id=None
        for line in p.stdout:
            f=json.loads(line)
            q=body(f) if binding=="http-client" else f
            m=q["method"]
            methods.append(m)
            if m=="tools/call":call_id=q["id"]
            if m=="notifications/cancelled":cancellations.append(q["params"]["requestId"])
            if "id" not in q:
                if binding=="http-client":packet(p,f,None)
                continue
            r=copy.deepcopy(answer(rev,q))
            v=r['result']
            if m=="initialize" and k.startswith("task") and k!="task-absent":
                call={"task-false":False,"task-null":None,"task-string":"yes"}.get(k,{})
                v["capabilities"]["tasks"]={"requests":{"tools":{"call":call}}}
            if m=="tools/list":
                t=v["tools"][0]
                if k.startswith("task"):
                    t["execution"]={"taskSupport":{"task-empty":None,"task-optional":"optional","task-future":"future"}.get(k,"required")}
                if k=="schema-title": t['inputSchema']['title']='Test'
                if k=="bad-type": t['inputSchema']['properties']['units']['type']='string'
                if k=="extra-constraint": t['inputSchema']['minProperties']=1
            if m=="tools/call":
                if k=="uncorrelated":r['id']+=1
                if k=="null-result":v['resultType']=None
                if k=="typed-error":v.update(isError=True,structuredContent={"cents":"750","currency":"PLN"})
                if k=="omitted":v.pop('resultType',None)
                if k=="text":v.pop('structuredContent')
            if binding=="http-client":packet(p,f,r)
            else:send(p,r)
        diag=p.stderr.read().decode()
        rc=p.wait(timeout=5)
        label=next((x for x in ["BadDiscovery","TaskRequired","UnsupportedSchema","SchemaMismatch","BadPage","InvalidEnvelope","accepted","OutputFailure","Uncorrelated"] if x in diag),diag[-100:])
        gated=rev=="nov" and k in ("task-false","task-null","task-string")
        want={"bad-type":"SchemaMismatch","extra-constraint":"UnsupportedSchema","null-result":"InvalidEnvelope","typed-error":"OutputFailure","text":"OutputFailure"}
        if rev=="nov":want.update({"task-required":"TaskRequired","task-empty":"BadPage","task-future":"BadPage"})
        expected="BadDiscovery" if gated else want.get(k,"accepted")
        detected=[]
        if k=="uncorrelated":
            assert rc==1 and methods.count("tools/call")==1,(rev,binding,diag)
            assert cancellations==([call_id] if binding=="client" else []),methods
            label=mismatch(binding,diag)
            detected.append(rejects("wrong terminal cause",mismatch,binding,"terminal BadPage"))
            detected.append(rejects("missing terminal cause",mismatch,binding,"BadPage"))
        else:
            assert label==expected and (rc==0)==(expected=="accepted"),(rev,binding,k,label,diag)
            assert methods.count("tools/call")==int(expected not in ("BadDiscovery","TaskRequired","BadPage","SchemaMismatch","UnsupportedSchema")),methods
        if gated:assert methods==["initialize"],methods
        log("client",rev=rev,binding=binding,variant=k,methods=methods,outcome=label,rc=rc,detected=detected)
# A schema may be absent. The empty schema {} is a separate, present value.
shapes = {
    "scalar": {"type":"string"},
    "array": {"type":"array"},
    "unspecified": {},
    "plain-object": {"type":"object"},
    "nested-ok": {"type":"object","properties":{"x":{"type":"string"}}},
    "duplicate": {"type":"object","required":["a","a"]},
    "nested-limit": {"type":"object","properties":{"x":{"minimum":False}}},
    "nested-type": {"type":"object","properties":{"x":{"type":"bogus"}}},
    "nested-required": {"type":"object","properties":{"x":{"required":7}}},
    "bad-title": {"type":"object","title":5},
}

def hours(rev,k,binding="stdio"):
    http = binding == "http"
    command = [sys.argv[1],"http-text",rev] if http else [root/'Buyer','display-'+rev]
    with subprocess.Popen(command,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,bufsize=0) as p:
        steps=[]
        for line in p.stdout:
            frame=json.loads(line)
            q=body(frame) if http else frame
            m=q['method']
            steps.append(m)
            if "id" not in q:
                if http:packet(p,frame,None)
                continue
            r=copy.deepcopy(answer(rev,q))
            v=r["result"]
            if m=="tools/list":
                shape={"type":"object"}
                if k=='open-described':shape['description']='No arguments'
                if k=='open-title':shape['title']='No arguments'
                if k=='open-explicit':shape['additionalProperties']=True
                if k=='open-fields':shape.update(properties={},required=[])
                if k=='closed-described':shape.update(description='No arguments',additionalProperties=False)
                if k=='constrained':shape['minProperties']=1
                t={"name":"shop.hours","description":"Hours","inputSchema":shape}
                if k=='bad-required':t['outputSchema']={"type":"object","required":False}
                if k=='bad-type':t['outputSchema']={"type":"future-type"}
                if k=='bad-limit':t['outputSchema']={"type":"integer","minimum":"zero"}
                if k=='dialect':t['outputSchema']={"type":"object","$schema":"https://example.org/other"}
                if k=='typed':t['outputSchema']={"type":"object","additionalProperties":False}
                if k in shapes:t["outputSchema"]=shapes[k]
                v['tools']=[t]
            if m=="tools/call":
                v['content']=[{"type":"text","text":"open 9–5"}]
                if k=='typed':v['structuredContent']={}
                else:v.pop('structuredContent')
            if http:packet(p,frame,r)
            else:send(p,r)
        diag=p.stderr.read().decode()
        rc=p.wait(timeout=4)
        label=next((x for x in ["UnsupportedSchema","SchemaMismatch","BadPage","displayed"] if x in diag),diag[-100:])
        ok=k not in ["constrained","bad-required","bad-type","bad-limit","dialect"]
        if k in shapes:
            ok=k in ("plain-object","nested-ok") or (rev=="jul" and k in ("scalar","array","unspecified"))
        assert rc==(0 if ok else 1) and steps.count("tools/call")==int(ok) and label==("displayed" if ok else "UnsupportedSchema"),(rev,binding,k,steps,diag)
        log('hours',rev=rev,binding=binding,variant=k,methods=steps,outcome=label,rc=rc)
def serve(rev,binding):
    with process(binding,rev) as p:
        if binding=="http":port=read(p)
        session={}
        def one(q):
            if binding=="http":
                hs={"Mcp-Method":q['method'],"MCP-Protocol-Version":NOV if rev=="nov" else JUL,**session}
                if q['method']=="tools/call" and rev=="jul":
                    hs.update({"Mcp-Name":"shop.quote","Mcp-Param-Region":"north"})
                status,headers,response=post(port,q,hs)
                if 'mcp-session-id' in headers:session["Mcp-Session-Id"]=headers['mcp-session-id']
                return status,response
            send(p,q)
            return None,read(p) if "id" in q else None
        if rev=="nov":
            assert "result" in one(hello)[1]
            assert one(ready)[1]==None
        for i,k in enumerate(['normal','missing-version','unsupported-version','missing-method','invalid-id','unimplemented','case','task','follow'],20):
            params={"name":"shop.quote","arguments":{"units":3,"region":"north"}}
            if rev=="jul":params["_meta"]=copy.deepcopy(meta)
            q=rpc(i,"tools/call",params)
            if k=='missing-version':params.get('_meta',{}).pop('io.modelcontextprotocol/protocolVersion',None)
            if k=='unsupported-version' and rev=='jul':params['_meta']['io.modelcontextprotocol/protocolVersion']=NOV
            if k=='missing-method':
                if binding=='http':continue
                q.pop('method')
            if k=='invalid-id':q['id']=False
            if k=='unimplemented':q['method']='example/unknown'
            if k=='case':params['name']='Shop.quote'
            if k=='task':params['task']={}
            if k=='follow':params['requestState']='sample'
            status,response=one(q)
            want={'missing-method':-32600,'unimplemented':-32601,'invalid-id':-32600,'case':-32602}
            if rev=='nov':want.update(task=-32601,follow=-32602)
            else:
                want.update({'missing-version':-32602,'unsupported-version':-32022})
                if binding=='http':want.update({'case':-32020,'unsupported-version':-32020})
            case=(rev,binding,k,i,want.get(k))
            server_reply(*case,status,response)
            detected=[]
            if k=="normal":
                missing=copy.deepcopy(response)
                del missing["result"]
                mixed=dict(response,error={"code":-32602,"message":"Invalid params"})
                wrong=copy.deepcopy(response)
                wrong["result"]["structuredContent"]["cents"]=749
                detected.append(rejects("missing result or error",server_reply,*case,status,missing))
                detected.append(rejects("mixed result and error",server_reply,*case,status,mixed))
                detected.append(rejects("wrong amount",server_reply,*case,status,wrong))
                if binding=="http":
                    detected.append(rejects("wrong status",server_reply,*case,400,response))
            log('server',rev=rev,binding=binding,variant=k,status=status,response=response,detected=detected)
        if binding=="http":stop(p)
        else:
            p.stdin.close()
            assert p.wait(timeout=5)==0
if sys.argv[2:]==["--roots"]:
    for rev in ["nov","jul"]:
        for binding in ["stdio","http"]:
            for k in ["open",*shapes]:hours(rev,k,binding)
    sys.exit(0)

for rev in ["nov","jul"]:
    for binding in ["client","http-client"]:
        for k in ["plain","task-absent","task-false","task-null","task-string","task-required","task-optional","task-empty","task-future","schema-title","bad-type","extra-constraint","uncorrelated","null-result","typed-error","omitted","text"]:
            client(rev,binding,k)
    for k in ['open','open-described','open-title','open-explicit','open-fields','closed-described','constrained','bad-required','bad-type','bad-limit','typed','dialect']:hours(rev,k)
    for binding in ['server','http']:serve(rev,binding)
