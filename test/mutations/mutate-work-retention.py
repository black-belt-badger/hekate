"""Require each fault to compile and fail its own witness after a passing control."""
from pathlib import Path
import tempfile,shutil
import trial
src=Path(__file__).resolve().parents[2]
def test(path,mode):
    return trial.run(["bash","test/integration/source.sh","--"+mode+"-only"],cwd=path,text=True,capture_output=True,timeout=140)
for mode in ("worker","work-retention","once"):
    base=test(src,mode)
    if base.returncode: raise RuntimeError(base.stdout+base.stderr)
for mode,old,new,why in [
    ("worker","tryTakeMVar cell","tryReadMVar cell","retained worker used"),
    ("worker","evaluate $ case answer of","pure $ case answer of","retained worker lazy"),
    ("work-retention","(attempt+1)","attempt","saved grant spent after restoration")]:
    with tempfile.TemporaryDirectory() as tmp:
        path=shutil.copytree(src,Path(tmp)/"trial",ignore=shutil.ignore_patterns("dist-newstyle",".git"))
        target=trial.target(path, "Attempt" if mode=="work-retention" else "Hekate")
        text=target.read_text()
        assert text.count(old)==1
        target.write_text(text.replace(old,new))
        result=test(path,mode)
        expected="user error ("+why+")"
        if result.returncode!=1 or expected not in result.stderr:
            raise RuntimeError(result.stdout+result.stderr)
        print("DETECTED",new,expected,flush=True)

# Isolate the contention witness by disabling both independent guards.
with tempfile.TemporaryDirectory() as tmp:
    path=shutil.copytree(src,Path(tmp)/"trial",ignore=shutil.ignore_patterns("dist-newstyle",".git"))
    target=trial.target(path,"Hekate")
    text=target.read_text()
    target.write_text(text.replace("tryTakeMVar cell","tryReadMVar cell"))
    gate=trial.target(path,"Attempt")
    gate.write_text(gate.read_text().replace("(attempt+1)","attempt"))
    result=test(path,"once")
    if result.returncode!=1 or "user error (same Work executed after contention)" not in result.stderr or "(Contended,Updated,1)" not in result.stdout:
        raise RuntimeError(result.stdout+result.stderr)
    print("DETECTED reusable cell plus frozen attempt",result.stdout.splitlines()[-1])
