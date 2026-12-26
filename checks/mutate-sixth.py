"""Fifth-review survivors and a positive control. Require named assertion failures."""
from pathlib import Path
import shutil
import trial
import subprocess
import tempfile

root=Path(__file__).resolve().parents[1]
cases=[
    ("Attempt","body + sum [","body + 0 * sum [","charge incoming headers"),
    ("Attempt","Nothing -> True -- older senders","Nothing -> False -- older senders","omitted resultType defaults to complete at server/discover"),
    ("Client","depth < 3","depth < 300","third follow-up closes interaction"),
    ("Client","n >= 0 && n <= 1","n >= 0 || n <= 1","priority (False,-1.0e-2)"),
    ("Client",'case field "nextCursor" page of','case (if null seen then Nothing else field "nextCursor" page) of',
     "opaque cursor finds a second-page match"),
]
def run(path):
    return trial.run(["bash","check.sh","--regression-only"],cwd=path,timeout=80,
                          stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)

original=run(root)
if original.returncode: raise RuntimeError(original.stdout)
for module,old,new,expected in cases:
    with tempfile.TemporaryDirectory() as tmp:
        path=Path(tmp)/"trial"
        shutil.copytree(root,path,ignore=shutil.ignore_patterns("dist-newstyle",".git"))
        target=path/"src"/"Hekate"/(module+".hs")
        source=target.read_text()
        assert source.count(old)==1,old
        target.write_text(source.replace(old,new))
        result=run(path)
        if not result.returncode or ("user error ("+expected+")") not in result.stdout:
            raise RuntimeError(expected+"\n"+result.stdout)
        print("DETECTED",expected,flush=True)
