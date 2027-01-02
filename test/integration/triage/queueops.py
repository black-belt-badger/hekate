"""Fresh queue test harness. Pass TRIAGE_DIR and TRIAGE_BIN."""
import json,os,sqlite3,subprocess as sp,sys,tempfile
from contextlib import closing,contextmanager
from pathlib import Path
if not __debug__: sys.exit("enable assertions")
src,exe=(Path(x).resolve() for x in sys.argv[1:])
NOV,JUL="2025-11-25","2026-07-28"
env={k:v for k,v in os.environ.items() if not k.startswith("TRIAGE_") and k!="GHCRTS"}
env.update(PYTHONDONTWRITEBYTECODE="1",LC_ALL="C.UTF-8")
def log(**fields):
    print(json.dumps(fields),flush=True)
def add(db,key,title):
    sp.run([os.environ["HEKATE_TRIAGE_BIN"], "peer","add",db,key,title],cwd=src,env=env,timeout=8,check=True)
def state(db):
    with closing(sqlite3.connect(db.resolve().as_uri()+"?mode=ro",uri=True)) as sql:
        return [sql.execute("SELECT ticket,title,version,assignee,operation FROM jobs ORDER BY ticket").fetchall(),
                [json.loads(e[0]) for e in sql.execute("SELECT intent FROM offers ORDER BY intent")]]
@contextmanager
def endpoint(db,day,via,extra=None):
    if via=="stdio":
        yield [exe,day,via,str(db)]
        return
    opts={**env,**(extra or {})}
    with sp.Popen([*([sys.executable, opts["TRIAGE_PEER"]] if "TRIAGE_PEER" in opts else [os.environ["HEKATE_TRIAGE_BIN"], "peer"]),"http",day,db],cwd=src,env=opts,stdout=sp.PIPE) as p:
        try: yield [exe,day,via,str(int(p.stdout.readline()))]
        finally:
            p.terminate()
            p.wait(timeout=5)
def parse(code,data):
    items=[json.loads(line) for line in data.split(b"\n") if line]
    assert items[-1]=={"cleanup":"Clean"},(code,data[-160:])
    result=items[-2]
    assert code==int(result["outcome"] not in ("inspected","claimed","verified"))
    return dict(**result,status=code,reviews=[e["review"] for e in items if "review" in e])
def cli(cmd,*args,answers=b"",extra=None):
    p=sp.run([*cmd,*args],input=answers,env={**env,**(extra or {})},cwd=src,capture_output=True,timeout=16)
    return parse(p.returncode,p.stdout)
