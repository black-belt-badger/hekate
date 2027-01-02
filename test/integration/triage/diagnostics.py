"""Show both sides of partial reads and distinguish local queue refusals on stdout."""
import os
import pty
import select
from scenarios import connect
from queueops import NOV, JUL, closing, endpoint, env, json, log, Path, sp, src, state, tempfile

key = "T-Ł"
title = 'Reply "Łódź"\nsecond line'
row = dict(ticket=key, title=title, version=1, assignee="", operation="")
hit = dict(key=key, outcome="inspected", details=dict(row=row))
miss = dict(key="missing", outcome="unresolved", details=dict(reason="No matching record"))
cases = {
    "missing-first": (["show","missing",key], "unresolved", dict(results=[miss,hit])),
    "missing-last": (["show",key,"missing"], "unresolved", dict(results=[hit,miss])),
    "operation-used": (["claim",key,"Ada","op"], "refused", dict(reason="Operation already used")),
    "edited-ticket": (["claim",key,"Ada","op"], "refused", dict(reason="Ticket changed or already assigned")),
    "unknown-refusal": (["show",key], "unresolved", dict(reason="Queue refused the request")),
}


def trial(folder, date, via, case, terminal):
    args, label, expected = cases[case]
    db, trace = folder/"jobs.db", folder/"calls"
    with closing(connect(db)) as sql:
        sql.execute("INSERT INTO jobs(ticket,title) VALUES(?,?)", (key,title))
        if case == "operation-used":
            sql.execute("INSERT INTO jobs VALUES('B','Other',2,'Bea','op')")
    before = db.read_bytes()
    options = dict(TRIAGE_CASE=case, TRIAGE_TRACE=str(trace), TRIAGE_PEER=str(Path(__file__).resolve().with_name("scenarios.py")))
    with endpoint(db,date,via,options) as cmd:
        def run(output):
            p = sp.run([*cmd,*args], cwd=src, env={**env, **options}, input=b"yes\nyes\n",
                       stdout=output, stderr=sp.PIPE, timeout=16)
            assert p.returncode == 1 and p.stderr.count(b"Type yes") == int(label=="refused"), p
            return p.stdout

        if terminal:
            master, slave = pty.openpty()
            try:
                run(slave)
                raw = b""
                while select.select([master], [], [], 0)[0]:
                    raw += os.read(master, 4096)
                line, = raw.decode().splitlines()
                name, body = line.split("  ", 1)
                result = dict(outcome=name, details=json.loads(body))
            finally:
                os.close(master)
                os.close(slave)
        else:
            events = list(map(json.loads, run(sp.PIPE).splitlines()))
            assert events[-1] == {"cleanup":"Clean"}
            result = events[-2]
    assert result == dict(outcome=label, details=expected), (date,via,case,terminal,result)
    calls = [json.loads(line) for line in trace.read_bytes().splitlines()]
    names = [e["name"] for e in calls if e.get("name")]
    assert names == (["queue.get","queue.claim"] if label=="refused" else ["queue.get"]*(len(args)-1))
    assert not any("committed" in e for e in calls)
    if case == "edited-ticket":
        assert state(db) == [[(key,"Edited",2,None,None)], []]
    else:
        assert db.read_bytes() == before
    return result


for day in (NOV,JUL):
    for binding in ("stdio","http"):
        for scenario in cases:
            observations = []
            for tty in (False,True):
                with tempfile.TemporaryDirectory() as work:
                    observations.append(trial(Path(work), day, binding, scenario, tty))
            assert observations[0] == observations[1]
            log(date=day, via=binding, case=scenario, terminalMatches=True, **observations[0])
