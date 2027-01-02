"""Run from any directory. Pass the extracted triage source, compiled exe and fresh trace directory."""
from pathlib import Path
import contextlib, json, os, sqlite3, subprocess as sp, sys, tempfile
if not __debug__: raise RuntimeError("Enable assertions")
tr,exe,out=map(lambda x:Path(x).resolve(),sys.argv[1:4])
out.mkdir()
here=Path(__file__).parent.resolve()
controlled=here/"controlled_peer.py"
nov,jul="2025-11-25","2026-07-28"
addressed=["T-9","Ada","work-9"]
def report(facts):
    k="-".join(facts[s] for s in ("date","via","case"))
    (out/(k+".json")).write_text(json.dumps(facts,indent=2)+"\n")
    print(json.dumps({k:v for k,v in facts.items() if k not in ("clients","events")}),flush=True)
def make(date,via,mode):
    with tempfile.TemporaryDirectory(dir=out) as d:
        db=Path(d)/"q.db"
        events=Path(d)/"events"
        sp.run([os.environ["HEKATE_TRIAGE_BIN"], "peer","add",db,"T-9","Resolve duplicate"],cwd=tr,check=True)
        env=dict(os.environ,PYTHONPATH=str(tr),MODE=mode,EVENTS=str(events),PYTHONDONTWRITEBYTECODE="1")
        for key in ["TRIAGE_WORKER_MS","TRIAGE_PEER","TRIAGE_CASE","TRIAGE_TRACE"]: env.pop(key,None)
        server=None
        yield_start=str(db)
        peer=controlled if mode not in ("plain-race","ordinary","plain-pinned") else None
        if peer==controlled: env["TRIAGE_PEER"]=str(controlled)
        if via=="http":
            server=sp.Popen(([sys.executable,peer] if peer else [os.environ["HEKATE_TRIAGE_BIN"],"peer"]) + ["http",date,db],text=True,stdout=sp.PIPE,cwd=tr,env=env)
            yield_start=server.stdout.readline().strip()
            assert yield_start.isdigit()
        def start(command):
            return sp.Popen([exe,date,via,yield_start,command,*addressed,*(["1","Resolve duplicate"] if command=="check" else [])],stdin=sp.PIPE,stdout=sp.PIPE,stderr=sp.PIPE,text=True,cwd=tr,env=env)
        def done(proc,lines=None,replies="yes\nyes\n"):
            raw,err=proc.communicate(replies,timeout=12)
            allrows=(lines or [])+[json.loads(l) for l in raw.splitlines()]
            return dict(code=proc.returncode,stderr=err,rows=allrows,label=allrows[-2]["outcome"],
                        promptCount=sum("review" in x for x in allrows),cleanup=allrows[-1]["cleanup"])
        def call(command,replies="yes\nyes\n"):
            with start(command) as proc:
                return done(proc,replies=replies)
        try:
            if mode=="plain-race":
                with start("claim") as a, start("claim") as b:
                    pa,pb=[],[]
                    for i in range(2 if date==jul else 1):
                        for proc,records in [(a,pa),(b,pb)]:
                            if i: proc.stdin.write("yes\n"); proc.stdin.flush()
                            while True:
                                raw=proc.stdout.readline()
                                assert raw
                                value=json.loads(raw); records.append(value)
                                if "review" in value:
                                    assert value["round"]==i
                                    break
                    winner=done(a,pa,"yes\n")
                    second=done(b,pb,"yes\n")
                    clients=[winner,second,call("check",""),call("claim","")]
            elif mode in ("plain-pinned","no-agreement"):
                clients=[call("claim-pinned"),call("claim"),call("claim-pinned",""),call("check","")]
            elif mode=="ordinary":
                clients=[call("claim"),call("check","")]
            else:
                clients=[call("claim")]
                if mode=="unhappy-exit":
                    clients.append(call("check",""))
        finally:
            if server is not None:
                server.terminate()
                server.wait(timeout=4)
        with contextlib.closing(sqlite3.connect(db)) as check:
            stored=check.execute("select * from jobs").fetchall()
        observed=[json.loads(r) for r in events.read_text().splitlines()] if events.exists() else []
        labels=[x["label"] for x in clients]
        codes=[x["code"] for x in clients]
        prompts=[x["promptCount"] for x in clients]
        blocks=[r.get("difference") for x in clients for r in x["rows"] if "blocked" in r]
        facts=dict(date=date,via=via,case=mode,labels=labels,exits=codes,prompts=prompts,blocks=blocks,
            cleanup=[x["cleanup"] for x in clients],stored=stored,clients=clients,events=observed)
        report(facts)
        if mode=="unhappy-exit":
            assert all(c["rows"][-1]==dict(cleanup="PeerFailed",endpoint="Clean",peerExit=7) for c in clients)
            assert all(not any(e.get("cleanup")=="Clean" for e in c["rows"]) for c in clients)
        else:
            assert all(c["rows"][-1]=={"cleanup":"Clean"} for c in clients)
        if mode in ("unhappy-exit","ordinary"):
            assert labels==["claimed","verified"] and codes==([1,1] if mode=="unhappy-exit" else [0,0])
        if mode=="plain-race":
            assert labels==["claimed","refused","verified","assignment-found"]
            assert codes==[0,1,0,1] and prompts==([2,2,0,0] if date==jul else [1,1,0,0])
        if mode in ("plain-pinned","no-agreement"):
            if mode=="plain-pinned" and date==jul:
                assert labels==["claimed","assignment-found","assignment-found","verified"] and codes==[0,1,1,0]
            else:
                assert labels==["not-issued","claimed","assignment-found","verified"] and codes==[1,0,1,0]
                assert clients[0]["rows"][-2]["details"]["reason"]==("OfferChanged" if date==jul else "UnsupportedAgreement")
                assert not any(e.get("proof") for e in observed)
                assert [e.get("called") for e in observed if "called" in e][-2:]==["queue.get","queue.receipt"] if observed else True
        if mode in ("combined","keys","required","nested-title"):
            assert labels==["declined"] and not any(prompts) and blocks==[{"combined":"/outputSchema/properties/title/description","keys":"/x~1y~0review","required":"/inputSchema/required","nested-title":"/outputSchema/properties/operation/title"}[mode]]
        if mode=="all-approved": assert labels==["claimed"] and "Name of the assignee" in clients[0]["stderr"]
        if mode=="late-approved": assert labels==["not-issued"] and clients[0]["rows"][-2]["details"]["reason"]=="OfferChanged"
        if labels[0]=="declined" or mode=="late-approved":
            assert stored==[("T-9","Resolve duplicate",1,None,None)] and not any(e.get("called")=="queue.claim" for e in observed)
        else:
            assert stored==[("T-9","Resolve duplicate",2,"Ada","work-9")]

for date in (nov,jul):
    for via in sys.argv[4:] or ("stdio","http"):
        for mode in ("ordinary","plain-race","plain-pinned","no-agreement","all-approved","late-approved","keys","combined","required","nested-title"):
            make(date,via,mode)
        if via=="stdio": make(date,via,"unhappy-exit")
