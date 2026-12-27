"""Mutate the live router and driver. Require the exact failed wire assertion."""
from pathlib import Path
import tempfile, shutil, subprocess
import trial

root=Path(__file__).resolve().parents[2]
def run(where):
    return trial.run(["bash","test/integration/source.sh","--wire-only"],cwd=where,timeout=80,
                          stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)

original=run(root)
if original.returncode: raise RuntimeError(original.stdout)
for name,old,new,expected in [
    ("Server","silent = pure (Response 202 [] B.empty)","silent = route","extra notification reply"),
    ("Stdio","when (k == ident)","when (k /= ident)","handler cancellation lost"),
    ("Stdio","sendControl && not initRequest","sendControl && initRequest","missing timeout cancellation"),
]:
    with tempfile.TemporaryDirectory() as tmp:
        path=Path(tmp)/"trial"
        shutil.copytree(root,path,ignore=shutil.ignore_patterns("dist-newstyle",".git"))
        target=trial.target(path,name,old)
        source=target.read_text()
        assert source.count(old)==1
        target.write_text(source.replace(old,new))
        result=run(path)
        if not result.returncode or ("AssertionError: "+expected) not in result.stdout:
            raise RuntimeError(expected+"\n"+result.stdout)
        print("DETECTED",expected,flush=True)
