"""Run the guides verbatim in private installed projects and inspect the durable effects."""
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys


def block(text, language):
    value, = re.findall(r"^`{3}" + language + r"\n(.*?)^`{3}$", text, re.M | re.S)
    return value


def read_log(file):
    return [json.loads(line) for line in file.read_text().splitlines()]


work, out = (Path(arg).resolve() for arg in sys.argv[1:])
dates = ["2025-11-25", "2026-07-28"]
external = work / "quick-start"
external.mkdir()
front = Path("README.md").read_text().split("## First call through Triage")[0]
guide = (work / "client/hekate-client/README.md").read_text()
for language, name in [("haskell", "Call.hs"), ("bash", "install.sh")]:
    source = block(front, language)
    assert source == block(guide, language), name
    (external / name).write_text(source)
env = dict(os.environ, HEKATE_CLIENT=str(work / "client"), HEKATE_SERVER=str(work / "server"))
with (out / "quick-start.log").open("w") as log:
    subprocess.run(["bash", "-x", "install.sh"], cwd=external, env=env, stdout=log, check=True)
output = (out / "quick-start.log").read_text().splitlines()
for date in dates:
    assert output.count(f'("{date}",["#ff0000"],ExitSuccess)') == 1
    assert output.count(f"PASS {date} red twice, tool refusal, -32602, red again, clean EOF") == 1

runtime = work / "triage/triage"
exe = subprocess.check_output(["cabal", "list-bin", "--offline", "-v0", "exe:triage"],
                              cwd=runtime, text=True).strip()
title = "Review the Łódź timetable"
first = dict(ticket="T-7", title=title, version=1, assignee="", operation="")
second = dict(first, ticket="T-8", title="Verify platform changes")
assigned = dict(first, version=2, assignee="Ada", operation="dispatch-7")
db = work / "demo.db"
guide = (runtime / "README.md").read_text().split("## Try it\n", 1)[1].split("\n## ", 1)[0]
demo = external / "try.sh"
demo.write_text(block(guide, "bash"))
with (out / "try.log").open("w") as log:
    subprocess.run(["bash", demo], cwd=runtime, env=dict(os.environ, TRIAGE_DEMO_DB=str(db)),
                   input="yes\nyes\n", text=True, stdout=log, check=True, timeout=90)
events = read_log(out / "try.log")
assert [r for r in events if "outcome" in r] == [
    dict(outcome="inspected", details=dict(rows=[first, second])),
    dict(outcome="claimed", details=dict(row=assigned)),
    dict(outcome="verified", details=dict(row=assigned, checked="approval", agreement="unknown"))]
prompts = [r for r in events if "review" in r]
assert [r["round"] for r in prompts] == [0, 1]
assert all(r["pinned"] and r["review"] == dict(ticket="T-7", title=title, expected=1, worker="Ada",
                                               operation="dispatch-7") for r in prompts)
assert [r for r in events if "cleanup" in r] == [{"cleanup": "Clean"}] * 3
with sqlite3.connect(db.as_uri() + "?mode=ro", uri=True) as conn:
    conn.row_factory = sqlite3.Row
    # Unassigned columns are NULL on disk and empty strings on the wire.
    stored = list(map(dict, conn.execute("select * from jobs order by ticket")))
    assert stored == [assigned, dict(second, assignee=None, operation=None)]
smoke = work / "read.db"
subprocess.run([sys.executable, "peer.py", "add", smoke, "T-7", title], cwd=runtime, check=True)
for date in dates:
    path = out / f"stdio-{date}.jsonl"
    with path.open("w") as log:
        subprocess.run([exe, date, "stdio", smoke, "show", "T-7"], cwd=runtime,
                       timeout=20, stdout=log, check=True)
    assert read_log(path)[-2:] == [dict(outcome="inspected", details=dict(row=first)), dict(cleanup="Clean")]
print("PASS both red profiles, packaged wrapper, reviewed assignment, receipt and independent reads")
