"""Every changed implementation must compile and disagree with the independent oracle."""
import trial
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
src = (root/"src/Hekate/Runtime.hs").read_text()
cases = [
    ("reply after write", "elem s [Writing,Sent] = (Answered", "s == Writing = (Answered"),
    ("close", "elem e [Expire,Cancel,Close]", "elem e [Expire,Cancel]"),
    ("flush", "Committed Flushed = Finished", "Committed Flushed = Committed"),
    ("running abandon", "elem s [Running,Prepared]", "s == Prepared"),
    ("write completion", "Writing Written = (Sent,[])", "Writing Written = (Writing,[])"),
    ("double write", "(Writing,[BeginWrite])", "(Writing,[BeginWrite,BeginWrite])"),
    ("sent cancel", "Sent -> (Stopped,Wake PossiblyIssued : [CancelIssued | e /= Close])",
       "Sent -> (Stopped,[Wake PossiblyIssued])"),
    ("held close", "Held -> (Stopped,[Wake NotIssued])",
       "Held | e == Close -> (Held,[])\n  Held -> (Stopped,[Wake NotIssued])"),
    ("premature reply", "elem s [Writing,Sent] = (Answered", "elem s [Held,Writing,Sent] = (Answered"),
    ("uncommitted failure", "elem s [Running,Prepared,Committed]", "s == Committed"),
    ("cancel after loss", "Writing -> (Stopped,[Wake PossiblyIssued])",
       "Writing -> (Stopped,[Wake PossiblyIssued,CancelIssued])"),
    ("unprepared commit", "server Prepared Commit = Committed",
       "server Running Commit = Committed\nserver Prepared Commit = Committed"),
    ("cancel after reply", "step _ _ Cancelling Reply = (Stopped,[])", "step _ _ Cancelling Reply = (Cancelling,[])"),
]
with tempfile.TemporaryDirectory() as temp:
    d = Path(temp)
    (d/"Hekate").mkdir()
    (d/"Main.hs").write_text("import Table\nmain = verify\n")
    def run(s):
        (d/"Hekate/Runtime.hs").write_text(s)
        return trial.run(["ghc","-XGHC2021","-fforce-recomp","-v0","-outputdir",".","-o","table","-i"+str(root/"checks"),"Main.hs"],
                              cwd=d,capture_output=True,text=True,timeout=20)
    baseline = run(src)
    if baseline.returncode: raise RuntimeError(baseline.stderr)
    for label,old,new in cases:
        assert src.count(old) == 1, label
        check = run(src.replace(old,new))
        if check.returncode == 0 or "user error (reviewed table changed)" not in check.stderr:
            raise RuntimeError(label+" "+check.stderr)
        print("DETECTED",label)
