"""Check cache, refusal, cancellation and writer lifetime."""
import shutil, tempfile
import trial
from pathlib import Path
src=Path(__file__).resolve().parents[2]
changes=[
    ("Attempt","skip registered retirement","attempt dispose",
     "attempt (dispose `seq` pure ())"),
    ("Client","forget prior page expiry","maybe (at+ttl) (min (at+ttl)) expiry",
     "maybe (at+ttl) (const (at+ttl)) expiry"),
    ("Client","skip refusal content validation","case blocks v of",
     'case (if field "isError" v == Just (Bool True) then Right [] else blocks v) of'),
    ("Stdio","answer reverse ping under July too","rev == November2025 ->",
     "rev `elem` [November2025,July2026] ->"),
    ("Client","positive control discard all list cursors",'case field "nextCursor" page of',
     'case (if length seen >= 0 then Nothing else field "nextCursor" page) of'),
    ("Attempt","ignore final close","if not alive then pure (Left ClosedScope)",
     "if not alive && False then pure (Left ClosedScope)"),
    ("Stdio","ignore job cancellation","if new == R.Suppressed || (closing",
     "if (closing && new == R.Suppressed) || (closing"),
    ("Output","forget writer poison","either (const False) (const True) r","either (const True) (const True) r"),
]
expect = [
    ("--cache-lifetime-hs","user error (registered disposal runs)"),
    ("--cache-lifetime-hs","user error (control rejects a later page that outlives the original observation)"),
    ("--cache-lifetime-hs","user error (validate metadata on refusal)"),
    ("--cache-lifetime-only","AssertionError: July must not answer reverse ping"),
    ("--regression-only","user error (opaque cursor finds a second-page match)"),
    ("--cache-lifetime-hs","user error (close wins final issue and survives interrupted join)"),
    ("--cache-lifetime-hs","user error (cancelled worker unwinds before EOF)"),
    ("--cache-lifetime-hs","user error (poison blocks every queued producer)"),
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
