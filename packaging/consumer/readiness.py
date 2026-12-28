"""November readiness. Compare pipelining with waiting for the rejected call."""
import json, os, subprocess, sys
if not __debug__:
    raise SystemExit("Enable assertions")

def wire(method,params,id_=None):
    q={"jsonrpc":"2.0","method":method,"params":params}
    if id_ is not None:
        q["id"]=id_
    return (json.dumps(q,separators=(",",":"))+"\n").encode()
hello=wire("initialize",dict(protocolVersion="2025-11-25",capabilities={},
    clientInfo={"name":"worker","version":"1"}),1)
bad=wire("notifications/initialized",{"_meta":False})
ready=wire("notifications/initialized",{})
early=wire("tools/call",{"name":"review","arguments":{"step":"early"}},2)
late=wire("tools/call",{"name":"review","arguments":{"step":"late"}},4)
listing=wire("tools/list",{},3)
probe=wire("tools/list",{},5)

def trial(exe,n,mode):
    p=subprocess.Popen([exe,"+RTS","-N"+str(n)],stdin=subprocess.PIPE,stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,bufsize=0)
    def write(b):
        assert len(b)<4096 and os.write(p.stdin.fileno(),b)==len(b)
    def read():
        return json.loads(p.stdout.readline())
    try:
        write(hello)
        assert read()["result"]["protocolVersion"]=="2025-11-25"
        write(bad+probe if mode in ["delayed","noRetry","batch","between"] else probe)
        denied=read()
        assert denied["id"]==5 and denied["error"]["code"]==-32600,denied
        prior=[]
        if mode=="delayed":
            write(early)
            prior.append(read())
            batch=ready+listing+late
        elif mode=="between":
            batch=early+listing+ready+late
        elif mode=="valid":
            batch=ready+early+listing+late
        elif mode=="noRetry":
            batch=early+listing
        else:
            assert mode in ["batch","noBad"]
            batch=early+ready+listing+late
        write(batch)
        out,diagnostic=p.communicate(timeout=5)
        assert p.returncode==0,(out,diagnostic)
        answers=prior+list(map(json.loads,out.splitlines()))
        by_id={x["id"]:x for x in answers}
        ids={2,3} if mode=="noRetry" else {2,3,4}
        assert set(by_id)==ids and len(answers)==len(ids),answers
        applied="result" in by_id[2]
        if applied:
            assert by_id[2]["result"]["content"][0]["text"]=="early"
        else:
            assert by_id[2]["error"]["code"]==-32600
        assert applied==(mode=="valid"), (n,mode,diagnostic,answers)
        if mode in ("noRetry","between"):
            assert by_id[3]["error"]["code"]==-32600
        else:
            assert by_id[3]["result"]["tools"][0]["name"]=="review"
        if mode!="noRetry":
            assert by_id[4]["result"]["content"][0]["text"]=="late"
        effects=json.loads(diagnostic)
        assert effects==(["early"] if applied else [])+([] if mode=="noRetry" else ["late"]),effects
        return dict(case=mode,capabilities=n,startingCode=denied["error"]["code"],
            earlyApplied=applied,effects=effects,replyOrder=[v["id"] for v in answers])
    finally:
        if p.poll() is None:
            p.kill()
            p.wait()

for mode in ("noRetry","delayed","valid","batch","noBad","between"):
    for i in range(8 if mode in ("batch","noBad","between") else 2):
        result=trial(sys.argv[1],int(sys.argv[2]),mode)
        print(json.dumps({**result,"sample":i}),flush=True)
