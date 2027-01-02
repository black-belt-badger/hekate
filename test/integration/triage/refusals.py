"""Compare actual terminal and redirected refusals on all five unknown declarations."""
from pathlib import Path
import json
import os
import pty
import subprocess as sp
import sys
import tempfile
from scenarios import NOV, JUL

if not __debug__:
    sys.exit("Enable assertions")
exe = Path(sys.argv[1]).resolve()
paths = {"initial-field": "/inputSchema/properties/worker/description",
         "initial-output": "/outputSchema/properties/assignee/description", "initial-title": "/title",
         "initial-annotation": "/annotations", "initial-meta": "/_meta"}


def exercise(date, via, label, title, folder):
    db, trace = Path(folder)/"queue.db", Path(folder)/"calls"
    sp.run([os.environ["HEKATE_TRIAGE_BIN"], "peer", "add", db, "A", title], check=True, timeout=6)
    env = dict(os.environ, TRIAGE_PEER=str(Path(__file__).resolve().with_name("scenarios.py")), TRIAGE_CASE=label, TRIAGE_TRACE=str(trace))
    before = db.read_bytes()
    proc = None
    try:
        address = db
        if via == "http":
            proc = sp.Popen([sys.executable, str(Path(__file__).resolve().with_name("scenarios.py")), "http", date, db], env=env, stdout=sp.PIPE)
            address = str(int(proc.stdout.readline()))
        cmd = [exe, date, via, address, "claim", "A", "Ada", "dispatch"]

        def run(output):
            p = sp.run(cmd, input=b"yes\nyes\n", stdout=output, stderr=sp.PIPE, env=env, timeout=15)
            assert p.returncode == 1 and not p.stderr
            return p.stdout

        # The CLI selects its display mode from stdout. Leave stderr separate
        # so even a brief approval prompt makes this check fail.
        master, slave = pty.openpty()
        try:
            run(slave)
            with os.fdopen(master, "rb", closefd=False) as stream:
                first = stream.readline().decode().rstrip("\r\n")
        finally:
            os.close(slave)
            os.close(master)
        quoted = json.dumps(title, ensure_ascii=False)
        assert first == (f'Declined "A" v1 {quoted} for "Ada" under "dispatch". '
                         f'Unexpected assignment terms at "{paths[label]}".'), first
        events = list(map(json.loads, run(sp.PIPE).splitlines()))
        assert events[-1] == {"cleanup": "Clean"} and events[-2]["outcome"] == "declined"
        assert not any("review" in x for x in events)
        block, = [x for x in events if "blocked" in x]
        assert block["intent"] == dict(ticket="A", title=title, expected=1, worker="Ada", operation="dispatch")
        assert block["difference"] == paths[label]
    finally:
        if proc is not None:
            proc.terminate()
            proc.wait(timeout=6)
    calls = [x["name"] for x in map(json.loads, trace.read_bytes().splitlines()) if x.get("name")]
    assert calls == ["queue.get", "queue.get"] and db.read_bytes() == before
    return first


for date in (NOV, JUL):
    for via in ("stdio", "http"):
        for label in paths:
            lines = []
            for name in ("Prepare July notices", 'Confirm "Łódź"\nmeeting'):
                with tempfile.TemporaryDirectory() as folder:
                    lines.append(exercise(date, via, label, name, folder))
            assert lines[0] != lines[1]
            print(json.dumps(dict(date=date, via=via, case=label, terminal=lines)), flush=True)
