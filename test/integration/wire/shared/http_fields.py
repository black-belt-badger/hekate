"""Exercise the stock compiled HTTP peer, the Python server and the stock response relay."""
import os
import base64, http.client, http.server, json, queue, subprocess as sp, sys, tempfile, threading
from contextlib import closing
from pathlib import Path
if not __debug__: sys.exit("enable assertions")
src=Path.cwd()
peer=None if sys.argv[1]=="--queue" else Path(sys.argv[1]).resolve()
if peer is not None:
    import relay
    assert Path(relay.__file__).resolve() == Path(__file__).resolve().parents[1] / "relay.py"
def record(**row):
    if row["server"]=="relay":
        assert row["received"]=="abc",row
    else:
        ordinary={"name":(200 if row["server"]=="triage" else 400,-32602),
                  "region":(200,None)}.get(row["key"],(404,-32601))
        expected=ordinary if row["case"] in {"ascii","encoded"} else (400,-32020)
        assert row["correlated"] and (row["status"],row["code"])==expected,row
        assert row["success"]==(expected==(200,None)),row
    print(json.dumps(row),flush=True)

def requests(mode,db):
    triage=mode=="triage"
    date="2026-07-28"
    if triage:
        sp.run([os.environ["HEKATE_TRIAGE_BIN"], "peer",'add',db,'A','Calendar'],cwd=src,check=True)
        before=db.read_bytes()
    cmd=[os.environ["HEKATE_TRIAGE_BIN"], "peer",'http',date,db] if triage else [peer,mode,'jul']
    with sp.Popen(cmd,stdin=sp.PIPE,stdout=sp.PIPE,cwd=src) as proc:
        try:
            port=int(proc.stdout.readline())
            i=0
            for key in ["name","prompt","resource","method"]+([] if triage else ["region"]):
                for case,value in [('encoded','café'),('latin-1','café'),('utf8','café'),('del','a\x7fb'),('mismatch','north'),('ascii','north')]:
                    if key=='method' and case=='encoded': continue
                    i+=1
                    literal=dict(ascii=b'north',mismatch=b'south',encoded=b'=?base64?'+base64.b64encode(value.encode())+b'?=',
                                 utf8=value.encode())[case] if case in ('ascii','mismatch','encoded','utf8') else value.encode('latin1')
                    method=dict(prompt='prompts/get',resource='resources/read',method=value).get(key,'tools/call')
                    params={'_meta':{'io.modelcontextprotocol/protocolVersion':date,'io.modelcontextprotocol/clientCapabilities':{}}}
                    headers={'Content-Type':'application/json','Accept':'application/json, text/event-stream','MCP-Protocol-Version':date,
                             'Mcp-Method':literal if key=='method' else method}
                    if key!='method':
                        params['uri' if key=='resource' else 'name']='shop.quote' if key=='region' else value
                        headers['Mcp-Name']='shop.quote' if key=='region' else literal
                    if method=='tools/call':
                        params['arguments']={'ticket':'A'} if triage else {'units':3,'region':value if key=='region' else 'north'}
                        if not triage: headers['Mcp-Param-Region']=literal if key=='region' else 'north'
                    body=json.dumps(dict(id=i,jsonrpc='2.0',method=method,params=params)).encode()
                    with closing(http.client.HTTPConnection('127.0.0.1',port,timeout=6)) as c:
                        c.request('POST','/mcp',body,headers)
                        r=c.getresponse()
                        raw=r.read()
                        if r.getheader("Content-Type","").startswith("text/event-stream"):
                            raw=next((line[6:] for line in raw.splitlines() if line.startswith(b'data: ')),b'')
                        try: msg=json.loads(raw)
                        except ValueError: msg={}
                        record(server=mode,key=key,case=case,status=r.status,code=msg.get("error",{}).get("code"),correlated=msg.get("id")==i,success="result" in msg)
        finally:
            proc.terminate()
            proc.wait(timeout=5)
    if triage: assert db.read_bytes()==before

class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_POST(self):
        self.rfile.read(int(self.headers['Content-Length']))
        self.send_response(200)
        self.send_header('Content-Type','application/json')
        self.send_header('Content-Length','2')
        self.send_header('Mcp-Session-Id','abc'+self.server.suffix)
        self.end_headers()
        self.wfile.write(b'{}')
with tempfile.TemporaryDirectory() as d:
    if peer is None:
        requests("triage",Path(d)/"triage.db")
        sys.exit(0)
    for mode in ("http","sse"): requests(mode,Path(d)/"triage.db")
for suffix in ('',' ','\t',' \t'):
    with http.server.HTTPServer(('127.0.0.1',0),Fixture) as server:
        server.suffix=suffix
        thread=threading.Thread(target=server.handle_request,daemon=True)
        thread.start()
        a=queue.Queue()
        messages=[]
        def deliver(msg):
            messages.append(msg)
            a.put({'pull' if 'headers' in msg else 'closed':1})
        relay.exchange(server.server_port,dict(exchange=1,headers=[],body='{}'),lambda:a.get(timeout=5),deliver)
        thread.join(timeout=3)
        assert not thread.is_alive() and 'body64' in messages[1]
        record(server='relay',suffix=suffix,received=dict(messages[0]['headers'])['Mcp-Session-Id'])
