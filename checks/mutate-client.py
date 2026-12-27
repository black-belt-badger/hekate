"""Each surviving v3 mutation must now compile and fail the named public regression."""
from pathlib import Path
import shutil
import trial
import subprocess
import tempfile

root=Path(__file__).resolve().parents[1]
cases=[
    ("Attempt",'get "id" v == rid, rid /= Nothing','rid /= Nothing',
     "control rejects mismatched reply ID"),
    ("Attempt","received >= deadline then bad Late","received == deadline then bad Late",
     "control rejects strictly late receipt"),
    ("Client",'maybe (Left BadContent) Right (get "content" v)',
     'maybe (Right []) Right (get "content" v)',"control rejects missing content"),
    ("Client",'elem scope [Just "private",Just "public"]','scope == scope',
     "control rejects missing list scope"),
    ("Attempt","generation PossiblyIssued Nothing Nothing True","generation NotIssued Nothing Nothing True",
     "live history reports pending issuance while the adapter holds a completed response"),
    ("Attempt","[Invoke,FollowUp]","[Invoke]",
     "a spent continuation cannot send twice after interruption"),
    ("Client","failure Declined Nothing","failure TransportLost Nothing",
     "decline revokes every alias"),
    ("Attempt","step tick deadline Held Issue","step 0 deadline Held Issue",
     "context lookup crossing cutoff prevents dispatch"),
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
