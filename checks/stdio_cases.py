"""Use the real stdio host. Compare same-direction IDs while a slow call is outstanding."""
from pathlib import Path
import sys,json
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"checks"))
from wire_helpers import process,wire,send,read,body,log,hello,ready,NOV,JUL,meta,rpc
for rev in ["nov","jul"]:
    for variant in ["ordinary","list","tool","ping"]:
        with process("server",rev) as p:
            if rev=="nov":
                send(p,hello)
                assert read(p)["result"]["protocolVersion"]==NOV
                send(p,ready)
            extra=dict(_meta=meta) if rev=="jul" else {}
            slow=rpc(5,"tools/call",dict(name="shop.quote",arguments=dict(region="slow",units=3),**extra))
            follow=slow if variant=="tool" else rpc(6 if variant=="ordinary" else 5,"ping" if variant=="ping" else "tools/list",extra)
            out,err=p.communicate(wire(slow)+b"\n"+wire(follow)+b"\n",timeout=4)
            replies=[json.loads(line) for line in out.splitlines()]
            ids=sorted(r["id"] for r in replies)
            log("overlapping IDs",rev=rev,variant=variant,ids=ids,keys=[sorted(r["result"]) for r in replies],exit=p.returncode,diagnostic=err.decode().strip())
            if variant!="ordinary":assert p.returncode and b"duplicate active ID" in err
            else:assert p.returncode==0 and ids==[5,6]
