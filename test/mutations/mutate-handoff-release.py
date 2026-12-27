"""Hold a real cursor in isolated copies, including the passing control."""
from pathlib import Path
import tempfile,shutil
import trial
src=Path(__file__).resolve().parents[2]
def run(kind,old,new,expected):
    with tempfile.TemporaryDirectory() as tmp:
        path=shutil.copytree(src,Path(tmp)/"trial",ignore=shutil.ignore_patterns("dist-newstyle",".git"))
        target=trial.target(path,"Hekate")
        s=target.read_text().replace("( Settings(..)","( holdCursor, Settings(..)") + """
holdCursor :: Interaction s a -> IO () -> IO ()
holdCursor (Interaction gate) f = withMVar gate (const f)
"""
        if old:
            assert s.count(old)==1
            s=s.replace(old,new)
        target.write_text(s)
        p=trial.run(["bash","test/integration/source.sh","--boundary-only"],cwd=path,capture_output=True,text=True,timeout=100)
        if expected is None:
            if p.returncode or "PASS independent claim release" not in p.stdout: raise RuntimeError(p.stdout+p.stderr)
            print(p.stdout.strip())
        else:
            if p.returncode!=1 or "user error ("+expected+")" not in p.stderr:raise RuntimeError(p.stdout+p.stderr)
            print("DETECTED",kind,expected)
run("control",None,None,None)
run("exit","`finally` retire first","`finally` (holdCursor owner (pure ()) >> retire first)","exit waits for cursor")
run("return","active <- C.releaseStep step","holdCursor owner (pure ()) >> pure ()\n          active <- C.releaseStep step","settle waits for cursor")
def check(path):
    return trial.run(["bash","test/integration/source.sh","--owner-handoff-only"],cwd=path,capture_output=True,text=True,timeout=100)
p=check(src)
if p.returncode:raise RuntimeError(p.stdout+p.stderr)
with tempfile.TemporaryDirectory() as tmp:
    path=shutil.copytree(src,Path(tmp)/"trial",ignore=shutil.ignore_patterns("dist-newstyle",".git"))
    target=trial.target(path,"Attempt")
    text=target.read_text()
    old="if alive then commit (Awaiting n)"
    assert text.count(old)==1
    target.write_text(text.replace(old,"if alive || not alive then commit (Awaiting n)"))
    p=check(path)
    if p.returncode!=1 or "user error (handoff after exit)" not in p.stderr: raise RuntimeError(p.stdout+p.stderr)
    print("DETECTED promotion after closure")
