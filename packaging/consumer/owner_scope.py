"""Observe nested cleanup ordering through the installed API over real pipes."""
import itertools,json,subprocess as sp,sys
if not __debug__: raise SystemExit("use assertions")
def wire(method,params,id_=None):
    q={"jsonrpc":"2.0","method":method,"params":params}
    if id_ is not None: q["id"]=id_
    return (json.dumps(q)+"\n").encode()
for cap,profile,scenario in itertools.product((1,4),("nov","jul"),("single","double","truncated","truncatedThenInterrupt","noticeThenInterrupt","distinct","truncatedTwice","truncatedFail")):
    with sp.Popen([sys.argv[1],profile,scenario,"+RTS","-N"+str(cap)],stdin=sp.PIPE,
                  stdout=sp.PIPE,stderr=sp.PIPE,bufsize=0) as p:
        try:
            def send(data):assert p.stdin.write(data)==len(data)
            meta={}
            if profile=="nov":
                send(wire("initialize",dict(protocolVersion="2025-11-25",capabilities={},
                          clientInfo={"name":"tester","version":"1"}),1))
                hello=json.loads(p.stdout.readline())
                assert hello["id"]==1 and "result" in hello
                send(wire("notifications/initialized",{}))
            else:
                meta["_meta"]={"io.modelcontextprotocol/protocolVersion":"2026-07-28",
                               "io.modelcontextprotocol/clientCapabilities":{}}
            send(wire("tools/call",dict(name="reservation",arguments={"step":"reserve"},**meta),"A"))
            assert p.stderr.readline()==b"booked\n"
            extra=b"{" if scenario.startswith("truncated") else b""
            if scenario=="noticeThenInterrupt":
                extra=wire("notifications/cancelled",dict(requestId="A"))
            output,diag=p.communicate(extra,timeout=5)
            assert not output and p.returncode==0,(scenario,output,diag)
            tokens=diag.decode().strip().strip("()").split(",")
            assert len(tokens)==3 and set(tokens)<={"True","False"},tokens
            killed,poolOpen,held=[t=="True" for t in tokens]
            assert killed==(scenario!="truncated")
            assert not held and poolOpen
            print(json.dumps(dict(profile=profile,cap=cap,scenario=scenario,killed=killed,
                                  poolOpenAtReturn=poolOpen,reservationHeld=held,replies=0)),flush=True)
        finally:
            if p.poll() is None:p.kill()
