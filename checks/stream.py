"""Independent loopback HTTP endpoint. Never parse events in the relay."""
import base64, http.server, json, subprocess, sys, threading
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"examples"))
from relay import exchange
JUL="2026-07-28"
def wire(v):
    return json.dumps(v,ensure_ascii=False,separators=(",",":")).encode()
def product(**ps):
    return dict(type="object",properties=ps,required=list(ps),additionalProperties=False)
number=dict(type="integer",minimum=-(2**53-1),maximum=2**53-1)
text=dict(type="string")
def header(name):
    if name.isascii() and name.strip()==name and not name.startswith("=?base64?"):
        return name
    return "=?base64?"+base64.b64encode(name.encode()).decode()+"?="

def exercise(case,name="shop.quote"):
    display=case=="display"
    mode="display="+name if display else ("http-cancel" if case=="cancel" else "http-client")
    if case=="reuse":mode="http-reuse"
    seen=[]
    disconnected=threading.Event()
    delivered=threading.Event()
    release=threading.Event()
    class Peer(http.server.BaseHTTPRequestHandler):
        def log_message(self,*_): pass
        def do_POST(self):
            req=json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            method=req["method"]
            assert self.headers["Mcp-Method"]==method and self.headers["MCP-Protocol-Version"]==JUL
            seen.append(method)
            result={"resultType":"complete"}
            if method!="tools/call":
                result.update(ttlMs=3000,cacheScope="private")
                if method=="server/discover":
                    result.update(supportedVersions=[JUL],capabilities={"tools":{}})
                else:
                    tool=dict(name=name,inputSchema=product(region=text,units=number))
                    if not display:tool.update(outputSchema=product(currency=text,cents=number))
                    result.update(tools=[tool])
            else:
                assert self.headers["Mcp-Name"]==header(name) and req["params"]["name"]==name
                result.update(content=[dict(type="text",text="displayed" if display else "Łódź")])
                if not display:result.update(structuredContent=dict(currency="PLN",cents=750))
            reply=wire(dict(jsonrpc="2.0",id=req["id"],result=result))
            self.send_response(200)
            block=case=="cancel" or (case=="reuse" and seen.count("tools/call")==1)
            stream=method=="tools/call"
            self.send_header("Content-Type","text/event-stream" if stream else "application/json")
            self.end_headers()
            if not stream:
                self.wfile.write(reply)
                return
            notice=wire(dict(jsonrpc="2.0",method="notifications/message",params=dict(level="info",data="Łódź")))
            event=b": alive\r\n\r\ndata: "+notice+b"\r\n\r\n"
            if case=="eof":event+=b"data: {"
            elif case=="invalid":event+=b"data: x\n\n"
            elif case=="oversize":event+=b"data: "+(b"x"*65537)+b"\n\n"
            elif not block:event+=b"data: "+reply.replace(b',"result":',b',\r\ndata: "result":')+b"\r\n\r\n"

            self.wfile.write(event)
            self.wfile.flush()
            delivered.set()
            if block:
                self.connection.settimeout(3)
                if self.connection.recv(1)==b"": disconnected.set()
            elif case!="eof":release.wait(5)
    with http.server.HTTPServer(("127.0.0.1",0),Peer) as server:
        thread=threading.Thread(target=server.serve_forever,args=(0.02,))
        thread.start()
        p=subprocess.Popen([sys.argv[1],mode,"jul"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
        def feed(obj):
            p.stdin.write(wire(obj)+b"\n")
            p.stdin.flush()
        try:
            for expected in ["server/discover","tools/list","tools/call"]*(2 if case=="reuse" else 1):
                frame=json.loads(p.stdout.readline())
                outcome=exchange(server.server_port,frame,lambda:json.loads(p.stdout.readline()),feed,
                                 4096 if case=="oversize" else 1)
                assert outcome["status"]==200 and seen[-1]==expected
                if expected!="tools/call":continue
                assert delivered.wait(2)
                if case=="cancel":assert disconnected.wait(2),"blocked socket was not closed"
                if case=="reuse" and len(seen)==3:
                    assert disconnected.wait(2) and p.poll() is None
                    continue
                code=p.wait(timeout=3)
                err=p.stderr.read()
                assert not p.stdout.read() and len(seen)==(6 if case=="reuse" else 3)
                if case=="reuse":assert code==0 and b"same client accepted" in err and b"deadline observed" in err,err
                elif case in ("ok","display"):assert code==0 and (b"displayed" if display else b"accepted") in err,err
                else:
                    diagnostic={"eof":b"SSE premature EOF","invalid":b"SSE malformed event",
                                "cancel":b"Deadline","oversize":b"SSE event budget"}[case]
                    assert code!=0 and diagnostic in err and b"PossiblyIssued" in err,err
                print(json.dumps(dict(case=case,name=name,attempts=seen,exit=code),ensure_ascii=False),flush=True)
        finally:
            release.set()
            if p.poll() is None:p.kill()
            p.wait()
            server.shutdown()
            thread.join()
for case in ["ok","eof","invalid","cancel","reuse","oversize"]:exercise(case)
for name in ["shop.view","Łódź"," pad ","=?base64?bm9ydGg=?="]:exercise("display",name)
