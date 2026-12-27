"""Independent loopback HTTP responder, actual host relay and actual Haskell client."""
import http.server,threading,sys,json,time,subprocess
from pathlib import Path
from wire_helpers import wire,answer,rpc,NOV,JUL,process,read,body,send,log,data
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"examples"))
from relay import exchange

def exercise(case):
    rev="jul" if case.startswith("jul") else "nov"
    seen=[]
    opened=threading.Event()
    release=threading.Event()
    class HTTP(http.server.BaseHTTPRequestHandler):
        protocol_version="HTTP/1.1"
        def log_message(self,*a):pass
        def do_POST(self):
            req=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            if "result" in req:
                assert req==dict(jsonrpc="2.0",id=95,result={})
                assert self.headers["MCP-Protocol-Version"]==NOV
                assert self.headers["Mcp-Session-Id"]=="test-pairing"
                seen.append("pong")
                self.send_response(202)
                self.send_header("Content-Length","0")
                self.end_headers()
                return
            method=req["method"]
            seen.append(method)
            status=200
            typ="application/json"
            if method=="notifications/initialized":
                msg=b""
                status=202
            else:
                reply=answer(rev,req)
                msg=wire(reply)
            if method=="tools/call":
                if case=="jul-plain":typ="text/plain"
                if case in ("nov-reverse","jul-reverse"):
                    typ="text/event-stream"
                    msg=data(dict(jsonrpc="2.0",id=95,method="ping"))+data(reply)
                if case.startswith("nov-404"):
                    assert self.headers.get("Mcp-Session-Id")=="test-pairing"
                    status=404
                    msg=b""
                    if case=="nov-404-stream":typ="text/event-stream"
            if case=="nov-404-second" and method=="tools/list" and seen.count(method)==2:
                status=404
                msg=b""
            self.send_response(status)
            self.send_header("Connection","close")
            if method=="initialize":self.send_header("Mcp-Session-Id","test-pairing" if seen.count(method)==1 else "fresh-pairing")
            self.send_header("Content-Type",typ)
            claimed=len(msg)
            if method=="tools/call" and case in ("jul-short","nov-404-wait","nov-404-second"):claimed+=19
            self.send_header("Content-Length",str(claimed))
            self.end_headers()
            if msg:self.wfile.write(msg)
            self.wfile.flush()
            if method=="tools/call":
                opened.set()
                if case in ("nov-404-wait","nov-404-second"):release.wait(3)
    with http.server.ThreadingHTTPServer(("127.0.0.1",0),HTTP) as srv:
        worker=threading.Thread(target=srv.serve_forever,args=(.01,))
        worker.start()
        try:
            mode="http-cancel" if case=="nov-404-wait" else "http-client"
            if case=="nov-404-second":mode="http-expire"
            with process(mode,rev) as p:
                exchanges=[]
                while True:
                    line=p.stdout.readline()
                    if not line:break
                    f=json.loads(line)
                    observed=exchange(srv.server_port,f,lambda:read(p),lambda pkt:send(p,pkt))
                    exchanges.append([body(f)["method"],observed["status"]])
                rc=p.wait(timeout=3)
                err=p.stderr.read()
                assert opened.is_set()
                if case=="nov-404-second":
                    assert rc==0 and b"ReconnectRequired before next list" in err and b"SessionExpired" in err,err
                    assert len(exchanges)==4 and exchanges[-1]==["tools/call",404]
                    root="expired and retired"
                elif case in ("jul-ok","nov-ok","nov-reverse"):
                    assert rc==0 and b"accepted" in err,err
                    if case=="nov-reverse":assert seen.count("pong")==1
                    root="accepted"
                elif case.startswith("nov-404"):
                    assert rc and b"SessionExpired" in err and seen.count("tools/call")==1,err
                    assert seen.count("initialize")== (1 if case.endswith("wait") else 2),err
                    if case.endswith("wait"):assert b"bodyIssue = Just Deadline" in err,err
                    if case.endswith("stream"):assert b"bodyIssue = Just BodyLost" in err,err
                    root="SessionExpired"
                else:
                    root={"jul-plain":"UnsupportedMedia","jul-short":"IncompleteBody","jul-reverse":"BodyLost"}[case]
                    assert rc and root.encode() in err and "pong" not in seen,err
                log(case,posts=exchanges,exit=rc,diagnosis=root)
        finally:
            release.set()
            srv.shutdown()
            worker.join()
for c in ["jul-reverse","jul-ok","jul-plain","jul-short","nov-ok","nov-404-json","nov-404-stream","nov-404-wait","nov-reverse","nov-404-second"]:exercise(c)
