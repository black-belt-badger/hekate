"""Portable acceptance observations. Run python3 -B arguments.py TRIAGE_DIR EXE."""
import contextlib, json, os, sqlite3, subprocess, sys, tempfile
from pathlib import Path
assert __debug__
if not __debug__: raise RuntimeError("Enable assertions")
tr,exe=map(lambda p:Path(p).resolve(),sys.argv[1:3])
nov,jul="2025-11-25","2026-07-28"
env={k:v for k,v in os.environ.items() if not k.startswith('TRIAGE_') and k!='GHCRTS'}
env.update(PYTHONDONTWRITEBYTECODE="1",LC_ALL="C.UTF-8")
def record(**data):
    print(json.dumps(data),flush=True)
def run(date,via):
  with tempfile.TemporaryDirectory() as tmp:
    db=Path(tmp)/'queue.sqlite'
    def add(key,title):
        subprocess.run([os.environ["HEKATE_TRIAGE_BIN"], "peer","add",db,key,title],cwd=tr,env=env,check=True)
    def rows():
        with contextlib.closing(sqlite3.connect(db)) as c:
            return (c.execute("select * from jobs order by ticket").fetchall(),
                    c.execute("select count(*) from offers").fetchone()[0])
    def call(*args,yes=b"yes\nyes\n"):
        p=None
        if via=="http":
            p=subprocess.Popen([os.environ["HEKATE_TRIAGE_BIN"], "peer","http",date,db],stdout=subprocess.PIPE,cwd=tr,env=env)
        try:
            addr=str(int(p.stdout.readline())) if p else str(db)
            cli=subprocess.run([exe,date,via,addr,*args],input=yes,capture_output=True,timeout=15,cwd=tr,env=env)
        finally:
            if p: p.terminate(); p.wait(timeout=4)
        events=[json.loads(line) for line in cli.stdout.split(b"\n") if line]
        if not events:
            assert cli.returncode==1 and b"usage:" in cli.stderr
            return dict(outcome="usage",prompts=0,exit=1)
        assert events[-1]=={"cleanup":"Clean"}
        prompts=[e["review"] for e in events if "review" in e]
        assert len(prompts)==cli.stderr.count(b"Type yes")
        result=events[-2]
        assert cli.returncode==int(result["outcome"] not in ["claimed","inspected","verified"])
        return dict(**result,prompts=len(prompts),exit=cli.returncode,
                    issued=sum(e["methods"].count('tools/call') for e in events if e.get("watch") and e["watch"]!="handoff"))
    if via == "stdio":
        for args in (["unknown"], ["check", "A", "Ada", "op", "oops", "Dispatch"]):
            assert call(*args)["outcome"] == "usage" and not db.exists()
    add('A','Dispatch')
    pristine=rows()
    normal=call("claim","A","Ada"," ")
    assert normal["outcome"]=="usage" and rows()==pristine
    op="\u2028"
    claim=call("claim","A","Ada",op)
    receipt=call("check","A","Ada",op,"1","Dispatch")
    assert rows()==pristine
    assert claim == receipt == normal
    for other in ("\u2029", "\u0085", "\u001c", "\u00a0"):
        assert call("check","A","Ada",other,"1","Dispatch") == normal
    record(date=date,via=via,case='blank-operation',ascii=normal,separator=claim,check=receipt,unchanged=True)
    op="line\u2028break"
    name="A\u0301da"
    title='Łódź\u2028Depot'
    add('B',title)
    cl=call('claim','B',name,op)
    ok=call('check','B',name,op,'1',title)
    bad=call('check','B','Áda',op,'1',title)
    changed=call('check','B',name,op,'1','Łódź\nDepot')
    same=call('show','B','B')
    both=call('show','X','X')
    assert (cl['outcome'],ok['outcome'],bad['outcome'],changed['outcome'])==('claimed','verified','unresolved','unresolved')
    assert same['details']['rows']==[ok['details']['row']]*2
    assert both['details']['results']==[dict(key='X',outcome='unresolved',details=dict(reason="No matching record"))]*2
    assert rows()==([('A','Dispatch',1,None,None),('B',title,2,name,op)],0)
    record(date=date,via=via,case='embedded-separator',prompts=cl['prompts'],outcomes=[x['outcome'] for x in (cl,ok,bad,changed,same,both)],stored=rows()[0][-1])
for date in (nov,jul):
    for via in sys.argv[3:] or ("stdio","http"):
        run(date,via)
