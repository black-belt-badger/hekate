"""Check cleanup evidence, public catalogues and notification validation."""
import shutil, tempfile
import trial
from pathlib import Path
src=Path(__file__).resolve().parents[2]
changes=[
("Attempt","ignore stop failure","(Left _,Right ()) -> StopFailed","(Left _,Right ()) -> Clean"),
("Client","reject public listings",'elem scope [Just "private",Just "public"]','scope == Just "private"'),
("Server","skip notification body version",'meta "protocolVersion" p /= Just (String (date rev))) = rejectNotification','False) = rejectNotification'),
("Client","control allow missing content",'maybe (Left BadContent) Right (get "content" v)','maybe (Right []) Right (get "content" v)'),
("Attempt","return clean from ticket on disposal failure","awaitCompletion (Ticket cell) = readMVar cell","awaitCompletion (Ticket cell) = readMVar cell >> pure Clean"),
]
expect = [
    ("--cleanup-catalogue-only","user error (stop and disposal matrix)"),
    ("--regression-only","user error (public cache at server/discover)"),
    ("--cleanup-catalogue-wire","AssertionError: notification body version"),
    ("--regression-only","user error (control rejects missing content)"),
    ("--cleanup-catalogue-only","user error (completion observers agree)"),
]
def run(path,mode):
    return trial.run(["bash","test/integration/source.sh",mode],cwd=path,text=True,capture_output=True,timeout=100)
for mode in sorted({m for m,_ in expect}):
    base=run(src,mode)
    if base.returncode: raise RuntimeError(base.stdout+base.stderr)
for (module,label,old,new),(mode,message) in zip(changes,expect,strict=True):
    with tempfile.TemporaryDirectory() as tmp:
        path=shutil.copytree(src,Path(tmp)/"trial",ignore=shutil.ignore_patterns("dist-newstyle",".git"))
        target=trial.target(path,module,old)
        original=target.read_text()
        assert original.count(old)==1,old
        target.write_text(original.replace(old,new))
        test=run(path,mode)
        if not test.returncode or message not in test.stderr:
            raise RuntimeError(label+"\n"+test.stdout+test.stderr)
        print("DETECTED",label,message,flush=True)
