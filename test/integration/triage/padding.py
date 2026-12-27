"""November response field padding after a July claim. python3 -B padding.py /path/to/triage /path/to/exe"""
import http.client, http.server, threading, sys
from pathlib import Path
sys.path.insert(0,str(Path(sys.argv[1]).resolve()))
from queueops import *  # shared seeding, process cleanup and JSON-lines parser only

def padded(db):
    op="x"*61000
    add(db,"A","Calendar")
    result=cli([exe,JUL,"stdio",db],"claim","A","Ada",op,answers=b"yes\nyes\n")
    log(case="initial",date=JUL,outcome=result["outcome"],reviews=len(result["reviews"]))
    assert result["outcome"]=="claimed"
    start=db.read_bytes()
    with endpoint(db,NOV,"http") as cmd:
        class Proxy(http.server.BaseHTTPRequestHandler):
            def log_message(self,*_): pass
            def do_POST(self):
                raw=self.rfile.read(int(self.headers["Content-Length"]))
                m=json.loads(raw)
                headers={k:v for k,v in self.headers.items() if k.lower() not in ("connection","host")}
                sid=self.headers.get("Mcp-Session-Id","")
                size=len(raw)+sum(4+len(k)+len(v) for k,v in headers.items() if k.lower() in ["mcp-protocol-version","mcp-session-id"])
                with closing(http.client.HTTPConnection("127.0.0.1",int(cmd[-1]),timeout=6)) as c:
                    c.request("POST","/mcp",raw,headers)
                    reply=c.getresponse()
                    data=reply.read()
                    self.send_response(reply.status)
                    for k,v in reply.getheaders():
                        if k.lower() not in ("server","date","connection"):
                            if k.lower()=="mcp-session-id":
                                assert m["method"]=="initialize" and not v.endswith((" ","\t"))
                                v+=pad
                            self.send_header(k,v)
                    seen.append((m["method"],size,len(sid)-len(sid.rstrip(" \t")),reply.status))
                    self.end_headers()
                    if data: self.wfile.write(data)
        with http.server.HTTPServer(("127.0.0.1",0),Proxy) as relay:
            t=threading.Thread(target=relay.serve_forever,args=(0.05,),daemon=True)
            t.start()
            try:
                def check(label,padding):
                    nonlocal pad,seen
                    pad=padding
                    seen=[]
                    p=sp.run([exe,NOV,"http",str(relay.server_port),"check","A","Ada",op,"1","Calendar"],
                        env=env,cwd=src,input=b"",capture_output=True,timeout=16)
                    r=parse(p.returncode,p.stdout)
                    assert not r["reviews"] and db.read_bytes()==start
                    log(case=label,initPad=len(pad),outcome=r["outcome"],code=p.returncode,budget=b"Budget" in p.stdout,
                        requests=seen)
                    assert r["outcome"]=="verified" and p.returncode==0 and b"Budget" not in p.stdout
                    assert [x[0] for x in seen]==["initialize","notifications/initialized","tools/list","tools/list","tools/call"]
                    assert all(x[2]==0 for x in seen) and seen[-1][1]==61185
                    return seen
                pad,seen="",[]
                expected=check("control","")
                bound=65536-expected[-1][1]
                for label,padding in [("one-space"," "),("fits"," "*bound),
                                      ("one-over"," "*(bound+1)),("tab-over","\t"*(bound+1)),
                                      ("mixed"," \t ")]:
                    assert check(label,padding)==expected
            finally:
                relay.shutdown()
                t.join()

with tempfile.TemporaryDirectory() as tmp:
    padded(Path(tmp)/"queue.db")
