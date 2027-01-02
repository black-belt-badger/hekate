"""Run from the extracted application with the absolute path of the compiled executable as argument."""
import json
import os
import sqlite3
import subprocess as sp
import sys
import tempfile
import time
from pathlib import Path

nov, jul = "2025-11-25", "2026-07-28"
exe = str(Path(sys.argv[1]).resolve())
os.environ["HEKATE_TRIAGE_BIN"] = exe
for date, other in [(nov, jul), (jul, nov)]:
    with tempfile.TemporaryDirectory() as work:
        db = Path(work) / "store.db"
        log = Path(work) / "trace.jsonl"
        sp.run([os.environ["HEKATE_TRIAGE_BIN"], "peer", "add", db, "R-3", "Verify Łódź timetable"], check=True)
        env = dict(os.environ, TRIAGE_TRACE=str(log), TRIAGE_PEER=str(Path(__file__).resolve().with_name("scenarios.py")),
                   TRIAGE_CASE="interrupt", PYTHONDONTWRITEBYTECODE="1")
        env.pop("TRIAGE_WORKER_MS", None)
        with sp.Popen([exe, date, "stdio", db, "claim", "R-3", "Eva", "claim-56"], text=True,
                      env=env, stdin=sp.PIPE, stdout=sp.PIPE, stderr=sp.PIPE) as client:
            try:
                client.stdin.write("yes\nyes\n")
                client.stdin.flush()
                deadline = time.monotonic() + 8
                # A nonempty commit marker is emitted only after the transaction
                # returns. The test peer withholds the reply while stdin is open.
                while not (log.exists() and b'"committed": "claim-56"' in log.read_bytes()):
                    if client.poll() is not None or time.monotonic() > deadline:
                        raise AssertionError("no commit before the process ended")
                    time.sleep(.01)
                assert client.poll() is None
            finally:
                if client.poll() is None:
                    client.kill()
            stdout, stderr = client.communicate(timeout=6)
            assert client.returncode == -9 and '"outcome":' not in stdout, (stdout, stderr)
        # Reopen through a different OS process and the other protocol date.
        env["TRIAGE_CASE"] = "normal"
        recovered = sp.run([exe, other, "stdio", db, "check", "R-3", "Eva", "claim-56", "1", "Verify Łódź timetable"],
                           text=True, capture_output=True, check=True, timeout=8, env=env)
        rows = list(map(json.loads, recovered.stdout.splitlines()))
        record = rows[-2]["details"]["row"]
        assert rows[-2]["outcome"] == "verified" and record["version"] == 2
        assert rows[-1] == {"cleanup": "Clean"}
        traces = list(map(json.loads, log.read_text().splitlines()))
        commit = [i for i,t in enumerate(traces) if t.get("committed")]
        assert len(commit) == 1
        tail = [t.get("name") for t in traces[commit[0]+1:] if t.get("name")]
        assert tail == ["queue.receipt"]
        with sqlite3.connect(db) as fresh:
            assert fresh.execute("SELECT ticket,assignee,operation,version FROM jobs").fetchall() == [
                ("R-3", "Eva", "claim-56", 2)]
        print(json.dumps(dict(profile=date, clientExit=client.returncode,
              recoveredWith=other, record=record, actionsAfterLoss=tail, commits=1)))
