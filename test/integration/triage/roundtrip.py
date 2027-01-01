"""Exercise stock and interrupted assignments against both profiles and bindings."""
import json
import os
import sqlite3
import subprocess as sp
import sys
import tempfile
from contextlib import closing, contextmanager
from pathlib import Path
from scenarios import JUL, NOV

if not __debug__:
    sys.exit("Enable assertions")
exe = Path(sys.argv[1]).resolve()


@contextmanager
def endpoint(date, via, path, loss, *, wrapper=False):
    env = os.environ.copy()
    env.pop("TRIAGE_PEER", None)
    env.pop("TRIAGE_WORKER_MS", None)
    if loss:
        env.update(TRIAGE_PEER=str(Path(__file__).resolve().with_name("scenarios.py")), TRIAGE_CASE="loss", TRIAGE_TRACE=str(path.with_suffix(".log")))

    def cli(*args):
        command = ["bash", "run.sh"] if wrapper else [exe]
        p = sp.run([*command, date, via, address, *args], env=env, input=b"yes\nyes\n" if args[0]=="claim" else b"",
                   capture_output=True, timeout=180 if wrapper else 16)
        events = list(map(json.loads, p.stdout.splitlines()))
        assert events and events[-1] == {"cleanup":"Clean"}, (date,via,args[0],p.returncode,p.stderr[-150:])
        result = events[-2]
        assert p.returncode == int(result["outcome"] not in ("claimed","verified","inspected"))
        return result, [e["review"] for e in events if "review" in e]

    if via == "stdio":
        address = str(path)
        yield cli
        return
    with sp.Popen([*([sys.executable, env["TRIAGE_PEER"]] if "TRIAGE_PEER" in env else [os.environ["HEKATE_TRIAGE_BIN"], "peer"]), via, date, path], env=env, stdout=sp.PIPE) as p:
        try:
            address = str(int(p.stdout.readline()))
            yield cli
        finally:
            p.terminate()
            p.wait(timeout=6)


def exercise(date, via, case, db):
    loss = case.endswith("-loss")
    scenario = case.removesuffix("-loss")
    title = "𝒜"*2480
    operation = "run" if scenario == "control" else "r"*512
    if scenario == "plain":
        title = "x"*32400
    if scenario == "nul":
        title = "Part 1\0Part 2"
    version = 9 if scenario in ("limit","over") else 1

    def successor():
        return dict(ticket="T-1", title=title, version=version+1, assignee="Ada", operation=operation)

    def size():
        return len(json.dumps(successor(), ensure_ascii=False, separators=(",",":")).encode())

    if version == 9:
        # Count a real escaped title, UTF-8 bytes and the extra successor digit.
        title = 'Ł"\\\n'*3500
        title += "x" * (61440 + int(scenario=="over") - size())
        assert size() == 61440 + int(scenario=="over")
    sp.run([os.environ["HEKATE_TRIAGE_BIN"], "peer","add",db,"T-1",title if scenario!="nul" else "import"], check=True)
    with closing(sqlite3.connect(db, isolation_level=None)) as sql:
        if version != 1 or scenario=="nul":
            sql.execute("update jobs set title=?, version=?", (title,version))
        fields = ["T-1", "Ada", operation]
        with endpoint(date, via, db, loss) as call:
            result, reviews = call("claim", *fields)
        blocked = scenario in ("over","nul")
        outcome = "not-issued" if blocked else ("check-receipt" if loss else "claimed")
        assert result["outcome"] == outcome, (case,date,via,result["outcome"])
        assert reviews == [dict(ticket="T-1",title=title,worker="Ada",operation=operation,expected=version)] * (
            0 if blocked else 2 if date==JUL else 1)
        if blocked:
            assert result["details"]["evidence"]=="NotIssued"
            assert ("title cannot" if scenario=="nul" else "receipt budget") in result["details"]["reason"]
        if loss:
            trace = list(map(json.loads, db.with_suffix(".log").read_text().splitlines()))
            assert [e["committed"] for e in trace if "committed" in e] == [operation]
            assert result["details"]["evidence"]=="PossiblyIssued"

        def inspect():
            assert not sql.execute("select 1 from offers").fetchall()
            assert sql.execute("select ticket,title,version,assignee,operation from jobs").fetchall() == [
                ("T-1",title,version,None,None) if blocked else tuple(successor().values())]
        inspect()
        reads = []
        if not blocked:
            if not loss:
                assert result["details"]["row"] == successor()
            for when, how in [(date,via), (JUL if date==NOV else NOV, "http" if via=="stdio" else "stdio")]:
                with endpoint(when, how, db, False) as call:
                    for command, expected in [(("check",*fields,str(version),title),"verified"),
                                              (("check",*fields),"assignment-found"), (("show","T-1"),"inspected")]:
                        observed, prompts = call(*command)
                        assert not prompts and observed["outcome"] == expected and observed["details"]["row"] == successor()
                        reads.append(expected)
                inspect()
        print(json.dumps(dict(date=date,via=via,case=case,rowBytes=size(),outcome=outcome,
                              approvals=len(reviews),commits=int(not blocked),reads=reads)), flush=True)


if __name__ == "__main__":
    for profile in (NOV,JUL):
        for transport in ("stdio","http"):
            for scenario in ("control","large","plain","limit","over","nul","large-loss","plain-loss","limit-loss"):
                with tempfile.TemporaryDirectory() as work:
                    exercise(profile,transport,scenario,Path(work)/"queue.db")
