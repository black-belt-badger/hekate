"""Direct dated peer checks over pipes and loopback HTTP."""
import os
import base64, json, select, subprocess as sp, sys, tempfile
from pathlib import Path
from http.client import HTTPConnection

if not __debug__: raise SystemExit("Enable assertions")
nov,jul="2025-11-25","2026-07-28"
prefix="io.modelcontextprotocol/"
def received(p):
    assert select.select([p.stdout],[],[],6)[0], "no response"
    raw=p.stdout.readline()
    return json.loads(raw) if raw else "EOF"
def encoded(name):
    return "=?base64?"+base64.b64encode(name.encode()).decode()+"?="

def run(via,date,tmp):
    http=via=="http"
    db=tmp/"queue.db"
    sp.run([os.environ["HEKATE_TRIAGE_BIN"],"peer","add",db,"D-1","Inspect a timetable"],check=True)
    args=[os.environ["HEKATE_TRIAGE_BIN"],"peer",via,date,db]
    with sp.Popen(args,stdin=sp.PIPE,stdout=sp.PIPE,stderr=sp.PIPE,bufsize=0) as p:
        serial=0
        session={}
        try:
            port=received(p) if http else None
            def step(label,method,params,notify=False,nameHeader=None,metadata=None,
                     expectedStatus=None,headerOverrides=None):
                nonlocal serial
                serial+=1
                q={"jsonrpc":"2.0","method":method}
                if not notify:q["id"]="audit-"+str(serial)
                if date==jul:
                    if metadata is None:
                        metadata={prefix+"protocolVersion":date,prefix+"clientCapabilities":{}}
                    params={**(params or {}),"_meta":metadata}
                if params is not None:q["params"]=params
                raw=json.dumps(q).encode()
                status=media=None
                if http:
                    heads={"Accept":"application/json, text/event-stream","Content-Type":"application/json",**session}
                    if method!="initialize":heads["MCP-Protocol-Version"]=date
                    if date==jul:
                        heads["Mcp-Method"]=method
                        if nameHeader is not None:heads["Mcp-Name"]=nameHeader

                    heads.update(headerOverrides or {})
                    conn=HTTPConnection("127.0.0.1",port,timeout=6)
                    try:
                        conn.request("POST","/mcp",raw,heads)
                        r=conn.getresponse()
                        status=r.status
                        media=r.headers.get_content_type()
                        if method=="initialize":
                            sid=r.getheader("Mcp-Session-Id")
                            assert sid
                            session["Mcp-Session-Id"]=sid
                        payload=r.read()
                        if notify: assert payload==b"", (label,payload)
                        try:reply=json.loads(payload) if payload else None
                        except ValueError:reply="not-json"
                    finally:conn.close()
                else:
                    p.stdin.write(raw+b"\n")
                    if notify:
                        # The next ordinary request is an ordering barrier.
                        barrier={"jsonrpc":"2.0","method":"tools/list","id":"after-"+str(serial),
                                 "params":{"_meta":params["_meta"]} if date==jul else {}}
                        p.stdin.write(json.dumps(barrier).encode()+b"\n")
                        after=received(p)
                        if after.get("id")==barrier["id"]:reply=None
                        else:reply=after;after=received(p)
                        assert after.get("id")==barrier["id"] and "tools" in after["result"],after
                    else:reply=received(p)
                if isinstance(reply,dict):
                    assert reply["jsonrpc"]=="2.0"
                    assert ("result" in reply)!=("error" in reply)
                    if not notify: assert reply.get("id")==q["id"]
                print(json.dumps(dict(date=date,via=via,case=label,request=q,
                    nameHeader=nameHeader,status=status,media=media,reply=reply)),flush=True)
                if notify: assert reply is None
                if http:
                    want=expectedStatus if expectedStatus is not None else (202 if notify else 200)
                    assert status==want,(label,status,reply)
                return reply
            if date==nov:
                hello=step("hello","initialize",dict(protocolVersion=nov,capabilities={},clientInfo={"name":"audit","version":"1"}))
                assert hello["result"]["protocolVersion"]==nov
                assert step("ready","notifications/initialized",{},True) is None
            else:
                assert step("discover","server/discover",{})["result"]["supportedVersions"]==[jul]
            ping=step("ping","ping",None,expectedStatus=404 if date==jul else 200)
            if date==nov: assert ping["result"]=={}
            else: assert ping["error"]["code"]==-32601
            first=step("first","tools/list",{})["result"]
            assert first["tools"]
            second=step("valid-cursor","tools/list",{"cursor":first["nextCursor"]})["result"]
            assert "nextCursor" not in second and {t["name"] for t in second["tools"]}=={"queue.claim","queue.receipt"}
            step("notice","notifications/org.example/changed",{},True)
            if date==jul:
                for label,setting in [("invalid-settings",False),("valid-settings",{})]:
                    answer=step(label,"server/discover",{},expectedStatus=400 if setting is False else 200,metadata={
                        prefix+"protocolVersion":jul,prefix+"clientCapabilities":{"extensions":{"org.example/panel":setting}}})
                    if setting is False: assert answer["error"]["code"]==-32602
                    else: assert answer["result"]["supportedVersions"]==[jul]
                if http:
                    notice="notifications/org.example/changed"
                    version={prefix+"protocolVersion":jul}
                    step("version-only",notice,{},True,metadata=version)
                    step("opaque-info",notice,{},True,metadata={**version,prefix+"clientInfo":False})
                    step("wrong-method",notice,{},True,expectedStatus=400,
                         headerOverrides={"Mcp-Method":"notifications/other"})
                    step("wrong-version",notice,{},True,expectedStatus=400,
                         headerOverrides={"MCP-Protocol-Version":nov})
                    step("missing-version",notice,{},True,metadata={prefix+"clientCapabilities":{}},
                         expectedStatus=400)
                    for label,fields in [("missing-capabilities",version),
                                         ("bad-info",{**version,prefix+"clientCapabilities":{},
                                                      prefix+"clientInfo":False})]:
                        answer=step(label,"server/discover",{},metadata=fields,expectedStatus=400)
                        assert answer["error"]["code"]==-32602
                    params=dict(name="queue.get",arguments={"ticket":"D-1"})
                    for variant,value in [("plain","queue.get"),("encoded",encoded("queue.get")),
                                          ("wrong",encoded("other")),("malformed","=?base64?%%?=")]:
                        answer=step(variant,"tools/call",params,nameHeader=value,
                                    expectedStatus=200 if variant in ("plain","encoded") else 400)
                        if variant in ("plain","encoded"):
                            assert answer["result"]["structuredContent"]["ticket"]=="D-1"
                        else: assert answer["error"]["code"]==-32020
                    # A matching name reaches routing. The peer has no resources/read method.
                    for label,source,value in [
                            ("overlap","=?base64?=","=?base64?="), ("empty","",""),
                            ("encoded-empty","",encoded("")), ("utf8","Łódź",encoded("Łódź")),
                            ("literal",encoded("other"),encoded(encoded("other")))]:
                        matched=label!="overlap"
                        answer=step(label,"resources/read",{"uri":source},nameHeader=value,
                                    expectedStatus=404 if matched else 400)
                        assert answer["error"]["code"]==(-32601 if matched else -32020)
            stale=step("obsolete-cursor","tools/list",{"cursor":"previous-catalogue"},expectedStatus=400)
            assert stale["error"]["code"]==-32602
            assert step("following","tools/list",{})["result"]["tools"]==first["tools"]
            p.stdin.close()
            if http: p.terminate()
            p.wait(timeout=4)
            if not http: assert p.returncode==0
        finally:
            if p.poll() is None: p.terminate()
            p.wait(timeout=4)

for via in ("stdio","http"):
    for date in (nov,jul):
        with tempfile.TemporaryDirectory() as work: run(via,date,Path(work))
