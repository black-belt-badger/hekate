"""Exercise the actual socket relay with a separate HTTP implementation."""
import http.server,json,sys,subprocess,threading,time
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"examples"))
from relay import exchange
JUL="2026-07-28"
def product(**ps):
    return dict(type="object",properties=ps,required=list(ps),additionalProperties=False)
number=dict(type="integer",minimum=-(2**53-1),maximum=2**53-1)
text=dict(type="string")
definition=dict(name="shop.quote",inputSchema=product(region=text,units=number),outputSchema=product(currency=text,cents=number))
for scenario in ["normal","joined","split","truncated","held-open"]:
    seen=[]
    second=threading.Event()
    concurrent=threading.Event()
    class Server(http.server.BaseHTTPRequestHandler):
        def log_message(self,*_):pass
        def do_POST(self):
            b=json.loads(self.rfile.read(int(self.headers['content-length'])))
            method=b['method']
            seen.append(method)
            value=dict(resultType="complete")
            if method!="tools/call":value.update(cacheScope="private",ttlMs=3000)
            if method=="server/discover":
                value.update(supportedVersions=[JUL],capabilities={"tools":{}})
            elif method=="tools/list":
                second.set()
                value.update(tools=[definition])
            else:value.update(content=[],structuredContent=dict(currency="PLN",cents=750))
            body=b"data: "+json.dumps(dict(jsonrpc="2.0",id=b["id"],result=value),separators=(",",":")).encode()+b"\n\n"
            self.send_response(200)
            self.send_header("Content-Type","text/event-stream")
            self.end_headers()
            if method=="server/discover" and scenario=="truncated":
                self.wfile.write(b"data: {")
            elif method=="server/discover" and scenario in ("joined","split"):
                assert len(body)+7<211
                if scenario=="joined":self.wfile.write(body+b": end\n\n")
                else:
                    self.wfile.write(body)
                    self.wfile.flush()
                    time.sleep(.10)
                    self.wfile.write(b": end\n\n")
            elif method=="server/discover" and scenario=="held-open":
                self.wfile.write(body)
                self.wfile.flush()
                if second.wait(2):concurrent.set()
            else:self.wfile.write(body)
    with http.server.ThreadingHTTPServer(("127.0.0.1",0),Server) as httpd:
        thread=threading.Thread(target=httpd.serve_forever,args=(.01,))
        thread.start()
        p=subprocess.Popen([sys.argv[1],"http-client","jul"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
        then=time.monotonic()
        try:
            expected=["server/discover"] if scenario=="truncated" else ["server/discover","tools/list","tools/call"]
            for method in expected:
                frame=json.loads(p.stdout.readline())
                assert json.loads(frame["body"])["method"]==method
                exchange(httpd.server_port,frame,lambda:json.loads(p.stdout.readline()),
                         lambda v:print(json.dumps(v),file=p.stdin,flush=True))
            rc=p.wait(timeout=3)
            elapsed=time.monotonic()-then
            err=p.stderr.read()
            assert seen==expected
            if scenario=="held-open":assert concurrent.wait(1)
            if scenario=="truncated":assert rc and "SSE premature EOF" in err and "Deadline" not in err and elapsed<3,err
            else:assert rc==0,err
            print(json.dumps(dict(scenario=scenario,seen=seen,exit=rc,elapsed=round(elapsed,3))),flush=True)
        finally:
            if p.poll() is None:p.kill()
            p.wait()
            httpd.shutdown()
            thread.join()
