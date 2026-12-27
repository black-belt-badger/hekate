"""Small concurrent batch at the declared application capacity, then one extra."""
from wire_helpers import process,send,read,hello,ready,meta,rpc,wire,log,code,NOV
import json
for rev in ["nov","jul"]:
    for n in [8,9]:
        with process("server",rev) as p:
            if rev=="nov":
                send(p,hello)
                assert read(p)["result"]["protocolVersion"]==NOV
                send(p,ready)
            batch=[rpc(i,"tools/call",dict(name="shop.quote",arguments=dict(region="slow",units=3),
                     **({"_meta":meta} if rev=="jul" else {}))) for i in range(10,10+n)]
            follow=rpc(77,"tools/list",dict(_meta=meta) if rev=="jul" else {})
            out,err=p.communicate(b"\n".join(map(wire,[*batch,follow]))+b"\n",timeout=5)
            ids=sorted(json.loads(x)["id"] for x in out.splitlines())
            log("parallel valid tool requests and independent list",rev=rev,calls=n,ids=ids,exit=p.returncode,diagnostic=err.decode().strip())
            assert p.returncode==0 and ids==list(range(10,10+n))+[77],err
            replies={x["id"]:x for x in map(json.loads,out.splitlines())}
            assert all("result" in replies[i] for i in [*range(10,18),77])
            if n==9:assert code(replies[18])==1001
