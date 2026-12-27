"""Check agreement, control identity, release grace and child acknowledgement."""
import shutil, tempfile
import trial
from pathlib import Path
src=Path(__file__).resolve().parents[1]
changes=[
    ("QuoteTerms","accept revision alone","supplied == agreement d",
     """case supplied of
          Object obj -> case KM.lookup "terms" obj of
            Just (Object termsObj) -> KM.lookup "revision" termsObj == Just (String (termsRevision (terms d)))
            _ -> False
          _ -> False"""),
    ("Attempt","discard control identity","controls=Control ident Nothing","controls=Control (if ident==Null then ident else Null) Nothing"),
    ("Attempt","cap release grace","timeout (releaseGraceUs cfg) (guardIO (action >>= evaluate))","timeout (min 50000 (releaseGraceUs cfg)) (guardIO (action >>= evaluate))"),
    ("Attempt","allow HTTP 200 on child","evaluate . force . ack code hs","evaluate . force . ack (if code==200 then 202 else code) hs"),
]
expect=[("--agreement-release-only","user error ("+case+")") for case in
        ["agreement late-price","preserve ping identity","permit after release slow","require reverse 202"]]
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
        if module=="QuoteTerms":original=original.replace("import Data.Aeson (Value,", "import qualified Data.Aeson.KeyMap as KM\nimport Data.Aeson (Value(..),")
        assert original.count(old)==1,old
        target.write_text(original.replace(old,new))
        test=run(path,mode)
        if not test.returncode or message not in test.stderr:
            raise RuntimeError(label+"\n"+test.stdout+test.stderr)
        print("DETECTED",label,message,flush=True)
