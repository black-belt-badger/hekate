"""Run all ten tag families. No executable runner starts on a partial pass."""
from concurrent.futures import ThreadPoolExecutor
from itertools import product
from pathlib import Path
import os
import shutil
import subprocess
import sys


out = Path(sys.argv[1])
# Record the effective inputs inside the original timeout. Leave the imported
# scripts, exit codes, diagnostics and all their own trace assertions intact.
os.environ["HEKATE_JAVA"] = shutil.which("java")
os.environ["PATH"] = str(Path(__file__).resolve().parent / "quint/capture") + os.pathsep + os.environ["PATH"]
families = "check reviewed admission intake delivery owner receipt response cleanup history".split()


def run(name):
    command = ["bash", "-x", f"docs/developer/formal/tla/{name}.sh", out / name]
    log = out / f"{name}-model.log"
    with log.open("w") as stream:
        result = subprocess.run([sys.executable, "tools/verification/deadline.py", "1800", *command],
                                stdout=stream, stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError(f"{command} exited {result.returncode}, see {log}")
    passed = [line for line in log.read_text().splitlines() if line.startswith("PASS ")]
    print(name, len(passed), "checks", flush=True)
    return passed


def schedules():
    """Compare every completed action and published ticket with the tagged table."""
    folder = out / "history"
    missing = (folder / "schedules-control/missing").read_text().splitlines()
    assert missing == ["TRUE-ok-failed-ok", "TRUE-ok-failed-failed"]
    with (out / "shutdown.tsv").open("w") as table:
        print("first", "release", "stop", "dispose", "candidate", "control", sep="\t", file=table)
        for first, release, stop, dispose in product(["FALSE", "TRUE"], *(3 * [["ok", "failed"]])):
            key = "-".join((first, release, stop, dispose))
            for variant in ["schedules", "schedules-control"]:
                trace = (folder / variant / f"{key}.log").read_text()
                if variant == "schedules-control" and key in missing:
                    assert "No error has been found" in trace
                    continue
                actions = [f'Finish("{release}")', f'Stop("{stop}")']
                if first == "TRUE":
                    actions.reverse()
                for step, action in enumerate(actions + [f'Dispose("{dispose}")', "Publish"], 2):
                    assert f"State {step}: <{action} line " in trace, (variant, key, step)
                assert f'ticket = <<"{release}", "{stop}", "{dispose}">>' in trace, key
            print("stop" if first == "TRUE" else "release", release, stop, dispose,
                  "published", "missing" if key in missing else "published", sep="\t", file=table)


with ThreadPoolExecutor(max_workers=int(os.environ["MODEL_JOBS"])) as pool:
    # A failed family must not cancel pending captures in unrelated families.
    jobs = {name: pool.submit(run, name) for name in families}
results = {name: job.result() for name, job in jobs.items()}
rows = Path("tools/verification/models.tsv").read_text().splitlines()
assert len(rows) == len(set(rows)) == 180
for family in families:
    expected = []
    for row in rows:
        name, check, trace = row.split("\t")
        if name == family:
            assert (out / name / trace).exists(), row
            expected.append(check)
    assert results[family] == expected, family
schedules()
(out / "models.tsv").write_text("\n".join(rows) + "\n")
print("PASS all 180 tagged outcomes and 16 shutdown schedules")
