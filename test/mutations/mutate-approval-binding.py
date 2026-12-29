"""Only an intended runtime witness counts. Compilation failures cannot pass."""
from pathlib import Path
import shutil
import trial
import tempfile

source = Path(__file__).resolve().parents[2]
cases = [
    ("Hekate", "Stopped terminal -> Halted h terminal", "Stopped _ -> Halted h why", "masked endpoint loss"),
    ("Hekate", "0 (Just version) summary", "0 (Just version) (summary >> Nothing)", "missing initial offer"),
    ("Hekate/Client", "approved /= def -> failure", "approved /= def && False -> failure", "changed declaration issued"),
    ("Hekate/Client", "generation /= sessionNo", "(generation /= sessionNo && False)", "old pairing reached invocation"),
    ("Hekate/Client", "poisonedAtExit /= Nothing", "poisonedAtExit /= Nothing && False", "invalid preparation reached approval"),
    ("Hekate/Client", "currentEpoch /= version", "currentEpoch /= version && False", "invalid preparation reached approval"),
]


def run(path):
    return trial.run(["bash", "test/integration/source.sh", "--approval-binding-only"], cwd=path, text=True,
                          capture_output=True, timeout=160)


base = run(source)
if base.returncode or base.stdout.count("PASS supervisor-review ") != 7 or base.stdout.count("PASS supervisor-stop ") != 16:
    raise RuntimeError(base.stdout + base.stderr)
for module, before, after, witness in cases:
    with tempfile.TemporaryDirectory() as tmp:
        path = shutil.copytree(source, Path(tmp)/"trial", ignore=shutil.ignore_patterns("dist-newstyle", ".git"))
        file = trial.target(path, module, before)
        original = file.read_text()
        if original.count(before) != 1:
            raise RuntimeError(before)
        file.write_text(original.replace(before, after))
        result = run(path)
        if result.returncode != 1 or ("user error (" + witness + ")") not in result.stderr:
            raise RuntimeError(result.stdout + result.stderr)
        print("DETECTED", before, witness, flush=True)
