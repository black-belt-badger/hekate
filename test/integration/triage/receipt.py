"""Probe the CLI across new processes observing the same record as the write response."""
import json, os, sqlite3, subprocess as sp, sys, tempfile
from pathlib import Path
from contextlib import closing
if not __debug__: raise RuntimeError("Enable assertions")
tr,exe,out=map(lambda x:Path(x).resolve(),sys.argv[1:4])
out.mkdir()
here=Path(__file__).parent.resolve()
peer=here/"receipt_peer.py"
nov,jul="2025-11-25","2026-07-28"
def run(date,via,mode):
    with tempfile.TemporaryDirectory(dir=out) as d:
        db=Path(d)/"q.db"
        calls=Path(d)/"calls"
        env=dict(os.environ,PYTHONPATH=str(tr),TRIAGE_PEER=str(peer),SHAPE=mode,
                 CALLS=str(calls),PYTHONDONTWRITEBYTECODE="1")
        env.pop("TRIAGE_WORKER_MS",None)
        sp.run([os.environ["HEKATE_TRIAGE_BIN"], "peer","add",db,"T-9","Original plan"],cwd=tr,check=True)
        def command(verb,answers,*approval):
            address=str(db)
            server=None
            if via=="http":
                server=sp.Popen([sys.executable,peer,"http",date,db],text=True,stdout=sp.PIPE,cwd=tr,env=env)
                address=server.stdout.readline().strip()
                assert address.isdigit()
            try:
                p=sp.run([exe,date,via,address,verb,"T-9","Ada","work-9",*approval],input=answers,capture_output=True,
                          text=True,cwd=tr,env=env,timeout=12)
            finally:
                if server is not None:
                    server.terminate()
                    server.wait(timeout=4)
            rows=list(map(json.loads,p.stdout.splitlines()))
            assert rows[-1]=={"cleanup":"Clean"}
            return dict(command=verb,exit=p.returncode,result=rows[-2],reviews=[r["review"] for r in rows if "review" in r],events=rows)
        a=command("claim-pinned" if mode=="pinned" else "claim","yes\nyes\n")
        b=command("check","")
        c=command("claim-pinned" if mode in ("pinned","unpinned") else "claim","")
        intent=a["reviews"][0]
        d=command("check","",str(intent["expected"]),intent["title"])
        people=[a,b,c,d]
        assert not d["reviews"]
        assert a["reviews"] and not b["reviews"] and not c["reviews"]
        assert intent == dict(ticket="T-9",title="Original plan",expected=1,worker="Ada",operation="work-9")
        tape=list(map(json.loads,calls.read_text().splitlines()))
        answers=[r["row"] for r in tape if r["row"] and r["row"]["operation"]]
        assert len(answers)==4 and all(r==answers[0] for r in answers)
        writes=[m for m in tape if m["tool"]=="queue.claim"]
        assert len(writes)==(2 if date==jul else 1)
        assert all(m["proof"]==(mode=="pinned") for m in writes)
        assert [r["tool"] for r in tape[-3:]]==["queue.receipt","queue.get","queue.receipt"]
        with closing(sqlite3.connect(db)) as check:
            stored=check.execute("select * from jobs").fetchall()
            assert stored==[("T-9","Original plan",2,"Ada","work-9")]
        labels=[x["result"]["outcome"] for x in people]
        codes=[x["exit"] for x in people]
        observed=dict(date=date,via=via,case=mode,labels=labels,exits=codes,intent=intent,
                    returned=answers[0],stored=stored,proof=[m["proof"] for m in writes])
        print(json.dumps(observed),flush=True)
        (out/f"{date}-{via}-{mode}.json").write_text(json.dumps({**observed,"clients":people,"calls":tape},indent=2)+"\n")
        if mode in ("title","revision"):
            assert labels==["check-receipt","assignment-found","assignment-found","unresolved"] and codes==[1,1,1,1]
            assert "receipt does not match approval" in d["result"]["details"]["reason"]
            assert a["result"]["details"]["reason"].startswith("Domain")
            assert all(x["result"]["details"]["row"]==answers[0] for x in (b,c))
        elif mode=="base":
            assert labels==["check-receipt","unresolved","unresolved","unresolved"] and codes==[1]*4
        elif mode=="other-worker":
            assert labels==["check-receipt","unresolved","already-assigned","unresolved"] and codes==[1]*4
        else:
            assert labels==["claimed","assignment-found","assignment-found","verified"] and codes==[0,1,1,0]
            assert d["result"]["details"]==dict(row=answers[0],checked="approval",agreement="unknown")
        for client in (b,c):
            if client["result"]["outcome"]=="assignment-found":
                assert client["result"]["details"]==dict(row=answers[0],checked="identity-only",agreement="unknown")
for date in (nov,jul):
    for via in sys.argv[4:] or ("stdio","http"):
        for problem in ("ordinary","base","other-worker","title","revision"):
            run(date,via,problem)
        if date==jul:
            run(date,via,"pinned")
            run(date,via,"unpinned")
