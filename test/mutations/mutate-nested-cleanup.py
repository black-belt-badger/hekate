"""A missing descent must fail specifically at the depth-two cleanup witness."""
from pathlib import Path
import tempfile,shutil
import trial
src=Path(__file__).resolve().parents[2]
def test(path):
    return trial.run(["bash","test/integration/source.sh","--operation-lifecycle-only"],cwd=path,text=True,capture_output=True,timeout=100)
base=test(src)
if base.returncode: raise RuntimeError(base.stdout+base.stderr)
with tempfile.TemporaryDirectory() as tmp:
    path=shutil.copytree(src,Path(tmp)/"trial",ignore=shutil.ignore_patterns("dist-newstyle",".git"))
    target=trial.target(path,"Hekate")
    text=target.read_text()
    original="maybe (pure ()) (close . C.nextStep) next"
    assert text.count(original)==1
    target.write_text(text.replace(original,"maybe (pure ()) (const (pure ())) next"))
    result=test(path)
    expected="user error (nested owner cleanup)"
    if result.returncode!=1 or expected not in result.stderr or "PASS 1 worker loss" not in result.stdout:
        raise RuntimeError(result.stdout+result.stderr)
    print("DETECTED missing nested cleanup",expected)
