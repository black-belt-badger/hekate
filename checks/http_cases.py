"""Use the real host and relay, an independent local responder and synthetic requests."""
import sys,threading,http.server,json
from pathlib import Path
src=Path(__file__).resolve().parents[1]
sys.path[:0]=[str(src/"checks"),str(src/"examples")]
from wire_helpers import process,wire,send,read,body,answer,data,log,NOV
from relay import exchange

def check(kind):
    calls=[]
    recovered=threading.Event()
    rev="nov" if kind.startswith(("ack","ready","setup")) else "jul"
    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version="HTTP/1.1"
        def log_message(self,*a):pass
        def do_POST(self):
            request=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
            method=request.get("method","pong")
            calls.append(method)
            status=200
            typ="application/json"
            declared=None
            if method=="pong":
                assert request==dict(jsonrpc="2.0",id=94+calls.count("pong"),result={})
                assert self.headers["MCP-Protocol-Version"]==NOV
                if kind!="setup":assert self.headers["Mcp-Session-Id"]=="sample"
                status=404 if kind.startswith("ack404") else 202
                payload=b"x" if kind=="ack-body" else b""
                if kind=="ack-short":declared=19
            elif method=="notifications/initialized":
                payload=b""
                status=202
                if kind=="ready-short":declared=19
            else:
                reply=answer(rev,request)
                payload=wire(reply)
                if (method=="tools/call" and kind.startswith("ack") and calls.count("tools/call")==1) or (method=="initialize" and kind=="setup"):
                    typ="text/event-stream"
                    count={"ack-eight":8,"ack-nine":9}.get(kind,1)
                    payload=b"".join(data(dict(jsonrpc="2.0",id=95+i,method="ping")) for i in range(count))+data(reply)
                if method=="tools/call" and kind.startswith("sse"):
                    typ="text/event-stream"
                    payload=data(reply)
                    if kind=="sse-bom":payload=b"\xef\xbb\xbf"+payload
                    if kind=="sse-cr":payload=payload.replace(b"\n",b"\r")
                    if kind=="sse-crlf":payload=payload.replace(b"\n",b"\r\n")
                    if kind=="sse-comment":payload=b": inline\n\n"+payload
                if kind=="json-short" and method=="tools/call":declared=len(payload)+19
            if method=="initialize" and calls.count("initialize")==2:
                assert not self.headers.get("Mcp-Session-Id")
                recovered.set()
            if method=="tools/list" and calls.count("tools/list")==2:
                assert self.headers["Mcp-Session-Id"]=="fresh"
            self.send_response(status)
            if method=="initialize":self.send_header("Mcp-Session-Id","sample" if calls.count(method)==1 else "fresh")
            self.send_header("Connection","close")
            self.send_header("Content-Type",typ)
            if method=="pong" and kind.startswith("ack-chunk"):
                self.send_header("Transfer-Encoding","chunked")
                payload=b"0\r\n\r\n" if kind=="ack-chunk" else b"2\r\nx"
            else:self.send_header("Content-Length",str(len(payload) if declared is None else declared))
            self.end_headers()
            if kind=="ack404-held" and method=="tools/call":
                self.wfile.write(data(dict(jsonrpc="2.0",id=95,method="ping")))
                self.wfile.flush()
                recovered.wait(timeout=3)
                return
            if payload:self.wfile.write(payload)
            self.wfile.flush()
    with http.server.ThreadingHTTPServer(("127.0.0.1",0),Handler) as server:
        thread=threading.Thread(target=server.serve_forever,args=(.01,))
        thread.start()
        try:
            with process("http-ping-reuse" if kind=="ack404-reuse" else "http-client",rev) as p:
                while True:
                    line=p.stdout.readline()
                    if not line:break
                    exchange(server.server_port,json.loads(line),lambda:read(p),lambda pkt:send(p,pkt),width=1 if kind=="sse-bom" else 17)
                rc=p.wait(timeout=4)
                err=p.stderr.read().decode()
                outcome=next((x for x in ["accepted","SessionExpired","IncompleteBody","BodyLost","InvalidEnvelope","TransportLost"] if x in err),err[:90])
                log(kind,posts=calls,exit=rc,outcome=outcome,diagnostic=err.splitlines()[0][:60])
                if kind.startswith("sse") or kind in ("ack","setup","ack-chunk"):
                    assert not rc and outcome=="accepted",err
                elif kind in ("ack-eight","ack-nine"):
                    assert calls.count("pong")==8 and (bool(rc)==(kind=="ack-nine")),err
                elif kind=="ack404-reuse":
                    assert rc==0 and "fresh lookup succeeded" in err and calls[5:]==["initialize","notifications/initialized","tools/list","tools/call"],err
                elif kind in ("ack404","ack404-held"):
                    assert rc and outcome=="SessionExpired" and "postStatus = Just 404" in err and calls.count("tools/call")==1 and calls.count("initialize")==2,err
                elif kind=="ack-body":
                    assert rc and outcome=="InvalidEnvelope","reject nonempty reverse acknowledgement"
                else: assert rc and outcome=="IncompleteBody",(kind,outcome,err)
        finally:
            server.shutdown()
            thread.join()
for case in ["ack","ack-eight","ack-nine","setup","ack-short","ack-body","ack404","ack404-held","ack404-reuse","ack-chunk","ack-chunk-short","ready-short","json-short","sse","sse-crlf","sse-comment","sse-bom","sse-cr"]:check(case)
