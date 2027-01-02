"""Supply the same elapsed duration at two subsecond phases to the July queue peer."""
import json, sys, tempfile, time, types
from pathlib import Path
if not __debug__: raise RuntimeError("Enable assertions")
sys.path.insert(0,str(Path(sys.argv[1]).resolve()))
import scenarios as peer

def trial(http,phase,elapsed):
    with tempfile.TemporaryDirectory() as work:
        path=Path(work)/'queue.db'
        q=peer.Peer(path,peer.JUL,http)
        try:
            q.db.execute("insert into jobs(ticket,title) values('A','Dispatch')")
            meta={peer.PREFIX+"protocolVersion":peer.JUL,peer.PREFIX+"clientCapabilities":{}}
            params={"name":"queue.claim","arguments":dict(target='A',subject='Dispatch',expected=1,worker='Ada',reference='ref'),"_meta":meta}
            body=dict(jsonrpc="2.0",method="tools/call",id=5,params=params)
            headers={"MCP-Protocol-Version":peer.JUL,"Mcp-Method":"tools/call","Mcp-Name":"queue.claim"} if http else {}
            start=1_800_000_000+phase
            peer.time=types.SimpleNamespace(time=lambda:start)
            status,_,initial=q.handle(body,headers)
            assert status==200 and initial["result"]["resultType"]=="input_required"
            expiry,=q.db.execute("select expires from offers").fetchone()
            params["requestState"]=initial["result"]["requestState"]
            body["id"]=6
            peer.time=types.SimpleNamespace(time=lambda:start+elapsed)
            status,_,final=q.handle(body,headers)
            assert status==200 and final["result"]["resultType"]=="complete"
            result=final["result"]
            assigned=not result.get("isError",False)
            row=tuple(q.db.execute("select ticket,title,version,assignee,operation from jobs").fetchone())
            if assigned:
                assert row==('A','Dispatch',2,'Ada','ref')
            else:
                assert row==('A','Dispatch',1,None,None)
                assert result["content"]==[dict(type="text",text="This review is no longer available")]
            assert not q.db.execute("select * from offers").fetchall()
            print(json.dumps(dict(date=peer.JUL,via="http" if http else "stdio",phase=phase,storedTTL=expiry-start,elapsed=elapsed,assigned=assigned,expected=elapsed<120)))
            return assigned
        finally:
            q.db.close()
for h in (False,True):
    for delay,expected in [(119,(True,True)),(119.5,(True,True)),(120,(False,False))]:
        assert tuple(trial(h,offset,delay) for offset in (0.125,0.875))==expected

# Exercise the packaged peer's real clock and durable cleanup too. Move the
# stored deadline into the past between processes so the test needs no sleep.
def native_expiry(via):
    import sqlite3
    from time import time
    from metadata import connection

    with tempfile.TemporaryDirectory() as work:
        db = Path(work) / "queue.db"
        call = dict(name="queue.claim", arguments=dict(target="A", subject="Dispatch",
                    expected=1, worker="Ada", reference="op"))
        with connection(peer.JUL, via, db) as request:
            request("server/discover", {}, {})
            with sqlite3.connect(db) as sql:
                sql.execute("insert into jobs(ticket,title) values('A','Dispatch')")
            start = time()
            call["requestState"] = request("tools/call", call, {})["requestState"]
            with sqlite3.connect(db) as sql:
                expiry, = sql.execute("select expires from offers where token=?",
                                      (call["requestState"],)).fetchone()
                assert start + 120 <= expiry <= time() + 120
                sql.execute("update offers set expires=?", (start,))
        with connection(peer.JUL, via, db) as request:
            request("server/discover", {}, {})
            answer = request("tools/call", call, {})
            assert answer["isError"] and answer["content"][0]["text"] == "This review is no longer available"
        with sqlite3.connect(db) as sql:
            assert sql.execute("select * from offers").fetchall() == []
            assert sql.execute("select version,assignee,operation from jobs").fetchall() == [(1,None,None)]


def legacy_followup(via):
    from contextlib import closing
    from metadata import connection

    with tempfile.TemporaryDirectory() as work:
        db = Path(work) / "queue.db"
        args = dict(target="T-7", subject='Łódź 🚆 "\\\b\f\x7f', expected=1,
                    worker="Ada", reference="op")
        with connection(peer.JUL, via, db) as request:
            request("server/discover", {}, {})
            with closing(peer.connect(db)) as sql:
                sql.execute("insert into jobs(ticket,title) values(?,?)", (args["target"], args["subject"]))
            token = request("tools/call", dict(name="queue.claim", arguments=args), {})["requestState"]
        with closing(peer.connect(db)) as sql:
            intent, = sql.execute("select intent from offers where token=?", (token,)).fetchone()
            assert intent == json.dumps(args, sort_keys=True)
            answer = peer.assign(sql, args, True, token)
            assert answer["structuredContent"]["version"] == 2
            assert not sql.execute("select token from offers").fetchall()


peer.time = time
for binding in ("stdio", "http"):
    native_expiry(binding)
    legacy_followup(binding)
