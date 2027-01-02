"""Read-only HTTP interoperability. Pass a quote peer executable, or --queue from Triage."""
import base64,http.client,json,os,sqlite3,subprocess as sp,sys,tempfile
from contextlib import closing
from pathlib import Path
if not __debug__: sys.exit("enable assertions")
src=Path.cwd()
quote=None if sys.argv[1]=="--queue" else Path(sys.argv[1]).resolve()
NOV,JUL="2025-11-25","2026-07-28"
env=dict(os.environ,PYTHONDONTWRITEBYTECODE="1",LC_ALL="C.UTF-8")

class Record(http.client.HTTPConnection):
    def send(self,data):
        if isinstance(data,bytes) and data.startswith(b"POST "):
            self.lines=data.split(b"\r\n\r\n",1)[0].split(b"\r\n")
        return super().send(data)

def exercise(kind,date,db):
    queue=kind=="triage"
    if queue:
        sp.run([os.environ["HEKATE_TRIAGE_BIN"], "peer","add",db,"A","Calendar"],env=env,cwd=src,check=True)
        pristine=db.read_bytes()
    command=[os.environ["HEKATE_TRIAGE_BIN"], "peer","http",date,db] if queue else [quote,"http","jul" if date==JUL else "nov"]
    with sp.Popen(command,env=env,cwd=src,stdin=sp.PIPE,stdout=sp.PIPE) as server:
        try:
            port=int(server.stdout.readline())
            def post(ident,method,params,fields):
                body=dict(jsonrpc="2.0",method=method,params=params)
                if ident is not None: body["id"]=ident
                with closing(Record("127.0.0.1",port,timeout=6)) as c:
                    c.request("POST","/mcp",json.dumps(body,separators=(",",":")).encode(),
                              {"Content-Type":"application/json","Accept":"application/json, text/event-stream",**fields})
                    r=c.getresponse()
                    raw=r.read()
                    msg=json.loads(raw) if raw else None
                    if ident is not None:
                        assert msg["id"]==ident and msg["jsonrpc"]=="2.0",msg
                    return r.status,r.getheader("Mcp-Session-Id"),msg,c.lines
            headers={"MCP-Protocol-Version":date}
            name="queue.get" if queue else "shop.quote"
            args=dict(ticket="A") if queue else dict(region="north",units=3)
            params=dict(name=name,arguments=args)
            expected=dict(ticket="A",title="Calendar",version=1,assignee="",operation="") if queue else dict(currency="PLN",cents=750)
            if date==NOV:
                code,sid,hello,_=post(1,"initialize",dict(protocolVersion=NOV,capabilities={},clientInfo=dict(name="calendar",version="1")),{})
                assert code==200 and sid and hello["result"]["protocolVersion"]==NOV
                headers["Mcp-Session-Id"]=sid
                assert post(None,"notifications/initialized",{},headers)[0]==202
            else:
                params["_meta"]={"io.modelcontextprotocol/protocolVersion":date,"io.modelcontextprotocol/clientCapabilities":{}}
                headers.update({"Mcp-Method":"tools/call","Mcp-Name":name})
                if not queue: headers["Mcp-Param-Region"]="north"
            seq=2
            for key,plain in headers.items():
                choices=[("plain",plain)]
                if key=="Mcp-Name":
                    choices.append(("base64","=?base64?"+base64.b64encode(name.encode()).decode()+"?="))
                for form,value in choices:
                    variants=[("control",value),("leading","\t "+value),("space",value+" "),("tab",value+"\t"),("again",value)]
                    if form=="base64":
                        for char,label in ((" ","decoded-space"),("\t","decoded-tab")):
                            variants.append((label,"=?base64?"+base64.b64encode((name+char).encode()).decode()+"?="))
                    for case,v in variants:
                        seq+=1
                        status,_,msg,lines=post(seq,"tools/call",params,{**headers,key:v})
                        emitted=[x for x in lines if x.lower().startswith(key.lower().encode()+b":")]
                        assert emitted==[(key+": "+v).encode()],emitted
                        row=msg.get("result",{}).get("structuredContent")
                        error=msg.get("error",{}).get("code")
                        if case.startswith("decoded-"):
                            assert status==400 and error==-32020 and row is None,(status,msg)
                        else:
                            assert status==200 and row==expected and error is None,(status,msg)
                        if queue: assert pristine==db.read_bytes()
                        print(json.dumps(dict(kind=kind,date=date,field=key,form=form,variant=case,line=emitted[0].decode(),
                                              id=seq,status=status,error=error,row=row)),flush=True)
            if queue:
                with closing(sqlite3.connect(db.resolve().as_uri()+"?mode=ro",uri=True)) as sql:
                    assert sql.execute("SELECT * FROM jobs").fetchall()==[("A","Calendar",1,None,None)]
                    assert not sql.execute("SELECT * FROM offers").fetchall()
        finally:
            server.terminate()
            server.wait(timeout=5)

for date in (NOV,JUL):
    with tempfile.TemporaryDirectory() as work:
        exercise("triage" if quote is None else "quote",date,Path(work)/"work.db")
