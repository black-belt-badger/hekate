"""Reintroduce each loss of evidence in an isolated copy of the runtime."""
from pathlib import Path
import shutil
import trial
import tempfile

root = Path(__file__).resolve().parents[2]
cases = [
    ("CleanupBoundary", "guardIO (action >>= evaluate)", "guardIO action",
     "Parent,Deferred,Success,Success) DriverFailure"),
    ("CleanupBoundary", "stopped <- attempt stop",
     "stopped <- try (unmask stop) :: IO (Either SomeException ())",
     "Stop,Success,Deferred,Success) Pending"),
    ("CleanupBoundary", "disposed <- attempt dispose",
     "disposed <- try (unmask dispose) :: IO (Either SomeException ())",
     "Dispose,Success,Success,Deferred) Pending"),
    ("ReplyScope", "    _ -> (prior,False)",
     "    ReplyGate ReadFinished False -> (ReplyGate ReadFinished True,False)\n    _ -> (prior,False)",
     "JoinLate,Failed BodyLost"),
]

def run(path, probe):
    return trial.run(["bash", "test/integration/source.sh", "--" + probe], cwd=path, text=True,
                          capture_output=True, timeout=160)

for name, count in (("CleanupBoundary", 70), ("ReplyScope", 23)):
    base = run(root, name)
    rows = [s for s in base.stdout.splitlines() if s.startswith("(")]
    if base.returncode or len(rows) != count or len(set(rows)) != count:
        raise RuntimeError(base.stdout + base.stderr)
for name, old, new, witness in cases:
    with tempfile.TemporaryDirectory() as tmp:
        path = shutil.copytree(root, Path(tmp)/"trial", ignore=shutil.ignore_patterns("dist-newstyle", ".git"))
        target = trial.target(path, "Attempt")
        original = target.read_text()
        if original.count(old) != 1:
            raise RuntimeError(old)
        target.write_text(original.replace(old, new))
        result = run(path, name)
        if result.returncode != 1 or not any("user error (" in line and witness in line
                                             for line in result.stderr.splitlines()):
            raise RuntimeError(result.stdout + result.stderr)
        print("DETECTED", name, witness, flush=True)
