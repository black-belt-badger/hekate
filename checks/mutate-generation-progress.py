"""Check observation generation, tariffs and progress token types."""
import shutil, tempfile
import trial
from pathlib import Path
src=Path(__file__).resolve().parents[1]
changes=[
    ("Client","initial generation","generationOf (Observer n _ _) = n","generationOf (Observer n _ _) = max 1 n"),
    ("QuoteTerms","negative tariff","integer n <= 0 || integer (unitPrice t) < 0","integer n <= 0"),
    ("Wire","progress text","validToken (String _) = True","validToken (String _) = False"),
]
expect=[("--generation-progress-only","user error ("+case+")") for case in
        ["observer generation zero","reject negative tariff","text and number progress tokens"]]
def run(path,mode):
    return trial.run(["bash","check.sh",mode],cwd=path,text=True,capture_output=True,timeout=100)
for mode in sorted({m for m,_ in expect}):
    base=run(src,mode)
    if base.returncode: raise RuntimeError(base.stdout+base.stderr)
for (module,label,old,new),(mode,message) in zip(changes,expect,strict=True):
    with tempfile.TemporaryDirectory() as tmp:
        path=shutil.copytree(src,Path(tmp)/"trial",ignore=shutil.ignore_patterns("dist-newstyle",".git"))
        target=path/"checks"/"fixtures"/"QuoteTerms.hs" if module=="QuoteTerms" else path/"src"/"Hekate"/(module+".hs")
        original=target.read_text()
        assert original.count(old)==1,old
        target.write_text(original.replace(old,new))
        test=run(path,mode)
        if not test.returncode or message not in test.stderr:
            raise RuntimeError(label+"\n"+test.stdout+test.stderr)
        print("DETECTED",label,message,flush=True)
