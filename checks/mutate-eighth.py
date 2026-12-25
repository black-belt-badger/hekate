"""Four independent seventh-review survivors. Every trial needs the intended failure."""
import shutil, subprocess, tempfile
from pathlib import Path
src=Path(__file__).resolve().parents[1]
changes=[
    ("Client","forget revision values",r'(revisionKey cfg >>= \k -> field "_meta" def >>= get k)',
     r'(fmap (const (""::Text)) (revisionKey cfg >>= \k -> field "_meta" def >>= (get k :: Value -> Maybe Text)))'),
    ("Attempt","ignore nonempty control acknowledgement","evaluate . force . ack code hs",
     "evaluate . force . ack code hs . fmap (const B.empty)"),
    ("Attempt","ignore configured first sample allowance","timeout (sampleGraceUs cfg) (sampleClock cfg res)",
     "timeout 50000 (sampleClock cfg res)"),
    ("Attempt","accept November null","Nothing -> True -- older senders",
     "Just Null | not modern -> True\n        Nothing -> True -- older senders"),
]
expect=[
    ("--eighth-only","user error (terms revision-value)"),
    ("--eighth-wire","AssertionError: reject nonempty reverse acknowledgement"),
    ("--eighth-only","user error (custom first sample allowance exceeds default)"),
    ("--eighth-wire","AssertionError: reject November explicit null"),
]
def run(path,mode):
    return subprocess.run(["bash","check.sh",mode],cwd=path,text=True,capture_output=True,timeout=100)
for mode in sorted({m for m,_ in expect}):
    base=run(src,mode)
    if base.returncode: raise RuntimeError(base.stdout+base.stderr)
for (module,label,old,new),(mode,message) in zip(changes,expect,strict=True):
    with tempfile.TemporaryDirectory() as tmp:
        path=shutil.copytree(src,Path(tmp)/"trial",ignore=shutil.ignore_patterns("dist-newstyle",".git"))
        target=path/"src"/"MCP"/(module+".hs")
        original=target.read_text()
        assert original.count(old)==1,old
        target.write_text(original.replace(old,new))
        test=run(path,mode)
        if not test.returncode or message not in test.stderr:
            raise RuntimeError(label+"\n"+test.stdout+test.stderr)
        print("DETECTED",label,message,flush=True)
