"""Move one final CLI request through an HTTP relay. No reply transformation or retries."""
from queueops import *
import http.client,http.server,threading

def exercise(date,variant,db):
    add(db,"A","Calendar")
    attempts=[]
    with endpoint(db,date,"http") as command:
        backend=int(command[-1])
        class Relay(http.server.BaseHTTPRequestHandler):
            def log_message(self,*_): pass
            def do_POST(self):
                raw=self.rfile.read(int(self.headers["Content-Length"]))
                message=json.loads(raw)
                params=message.get("params",{})
                claim=message["method"]=="tools/call" and params.get("name")=="queue.claim"
                follow="requestState" in params
                final=claim and (date==NOV or follow)
                headers={k:v for k,v in self.headers.items() if k.lower() not in ("host","connection")}
                changed=None
                if final:
                    key="mcp-name" if date==JUL else "mcp-protocol-version"
                    field,=[k for k in headers if k.lower()==key]
                    headers[field]+={"control":"","space":" ","tab":"\t"}[variant]
                    changed=[field,headers[field]]
                before=state(db) if claim else None
                with closing(http.client.HTTPConnection("127.0.0.1",backend,timeout=6)) as c:
                    c.request("POST","/mcp",raw,headers)
                    reply=c.getresponse()
                    data=reply.read()
                    if claim:
                        result=json.loads(data)
                        assert message["id"]==result["id"]
                        attempts.append(dict(follow=follow,field=changed,status=reply.status,
                                             error=result.get("error",{}).get("code"),before=before,after=state(db)))
                    self.send_response(reply.status)
                    for k,v in reply.getheaders():
                        if k.lower() not in ("server","date","connection"): self.send_header(k,v)
                    self.end_headers()
                    if data: self.wfile.write(data)
        with http.server.HTTPServer(("127.0.0.1",0),Relay) as server:
            t=threading.Thread(target=server.serve_forever,args=(0.05,),daemon=True)
            t.start()
            try:
                cmd=command[:-1]+[str(server.server_port)]
                result=cli(cmd,"claim-pinned" if date==JUL else "claim","A","Ada","dispatch",answers=b"yes\nyes\n")
            finally:
                server.shutdown()
                t.join()
    assert len(attempts)==(1+int(date==JUL)) and len(result["reviews"])==len(attempts)
    approval=result["reviews"][0]
    assert approval==dict(ticket="A",worker="Ada",title="Calendar",expected=1,operation="dispatch")
    assert result["reviews"]==[approval]*len(attempts)
    saved=db.read_bytes()
    with endpoint(db,JUL if date==NOV else NOV,"stdio") as cmd:
        check=cli(cmd,"check",approval["ticket"],approval["worker"],approval["operation"],str(approval["expected"]),approval["title"])
    assert db.read_bytes()==saved and not check["reviews"]
    assert [a["follow"] for a in attempts]==([False,True] if date==JUL else [False])
    assert all(a["status"]==200 and a["error"] is None for a in attempts)
    assert attempts[-1]["field"][1].endswith({"control":"","space":" ","tab":"\t"}[variant])
    assert result["outcome"]=="claimed" and check["outcome"]=="verified"
    assert result["details"]["row"]==check["details"]["row"]==dict(
        ticket="A",title="Calendar",version=2,assignee="Ada",operation="dispatch")
    assert state(db)==[[("A","Calendar",2,"Ada","dispatch")],[]]
    log(day=date,case=variant,claim=result,requests=attempts,stored=state(db),recovery=check,unchanged=True)
for day in (NOV,JUL):
    for case in ("control","space","tab"):
        with tempfile.TemporaryDirectory() as folder:
            exercise(day,case,Path(folder)/"queue.db")
