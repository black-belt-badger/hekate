"""A second signal arrives only after the handler has started unwinding."""
import json,subprocess,sys
if not __debug__:
    raise SystemExit("enable assertions")
def wire(method,params,id_=None):
    q={"jsonrpc":"2.0","method":method,"params":params}
    if id_ is not None:
        q["id"]=id_
    return (json.dumps(q)+"\n").encode()
def trial(rev,event):
    proc=subprocess.Popen([sys.argv[1],rev,event,"+RTS","-N"+sys.argv[2]],stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,stderr=subprocess.PIPE,bufsize=0)
    def send(data):
        assert proc.stdin.write(data)==len(data)
    def read(id_):
        resp=json.loads(proc.stdout.readline())
        assert resp["id"]==id_ and "result" in resp
    try:
        extra={"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28",
            "io.modelcontextprotocol/clientCapabilities":{}}} if rev=="jul" else {}
        if rev=="nov":
            send(wire("initialize",dict(protocolVersion="2025-11-25",capabilities={},
                          clientInfo={"name":"worker","version":"1"}),1))
            read(1)
            send(wire("notifications/initialized",{}))
        call=lambda step,i:wire("tools/call",dict(name="review",arguments={"step":step},**extra),i)
        notify=lambda fields:wire("notifications/cancelled",{"requestId":"A","reason":"stop",**fields})
        if event=="committed":
            send(call("release","A"))
            read("A")
            send(notify({})+notify({})+wire("tools/list",extra,2))
            read(2)
            finished,diag=proc.communicate(timeout=5)
            assert not finished
        else:
            if event=="concurrent":
                send(call("other","B"))
                assert proc.stderr.readline()==b"waiting\n"
            send(call("book","A"))
            assert proc.stderr.readline()==b"booked\n"
            if event in ("pending","shutdown"):
                if event=="pending":
                    send(notify({}))
                else:
                    send(b"{")
                    proc.stdin.close()
                    proc.stdin=None
                assert proc.stderr.readline()==b"releasing\n"
                finished,diag=proc.communicate(timeout=5)
                assert not finished
            else:
                send(notify({})+wire("tools/list",extra,2))
                read(2)
                assert proc.stderr.readline()==b"releasing\n"
                second={"repeat":{},"opaque":{"_meta":{"progressToken":False}},
                        "other":{"requestId":"other"},"wrongReason":{"reason":False},
                        "wrongMeta":{"_meta":[]}, "subscription":{"_meta":{"io.modelcontextprotocol/subscriptionId":False}},
                        "concurrent":{}, "failure":{}}
                if event=="truncated":
                    finished,diag=proc.communicate(b"{",timeout=5)
                    assert not finished
                else:
                    send((notify(second[event]) if event in second else b"")+wire("tools/list",extra,3))
                    read(3)
                    if event=="failure":
                        finished,diag=proc.communicate(timeout=5)
                        assert not finished
                    else:
                        finished,diag=proc.communicate(call("release",4),timeout=5)
                        msgs=[json.loads(line) for line in finished.splitlines()]
                        expected={4:"ready"}
                        if event=="concurrent": expected["B"]="done"
                        assert len(msgs)==len(expected)
                        assert {m["id"]:m["result"]["content"][0]["text"] for m in msgs}==expected,msgs
        assert proc.returncode==0
        ok,held,interrupted=diag.decode().strip().strip("()").split(",")
        assert ok in ("True","False") and held in ("True","False"),diag
        normal=ok=="True"
        unreleased=held=="True"
        assert normal==(event not in ("truncated","shutdown","failure","pending")),(event,diag)
        assert not unreleased and int(interrupted)==0,(event,diag)
        print(json.dumps(dict(profile=rev,event=event,normalExit=normal,cleanupInterrupted=int(interrupted),
                    bookingHeld=unreleased,bookReplies=int(event=="committed"))),flush=True)
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
for profile in ("nov","jul"):
    for case in ("single","repeat","opaque","other","wrongReason","wrongMeta","subscription","truncated",
                 "pending","shutdown","failure","concurrent","committed"):
        trial(profile,case)
