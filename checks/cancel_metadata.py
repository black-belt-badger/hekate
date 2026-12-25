"""A listing supplies an in-band barrier after cancellation, before release."""
import json, subprocess, sys
if not __debug__:
    raise SystemExit("Enable assertions")

SUB = "io.modelcontextprotocol/subscriptionId"
forms = [
    ("omitted",{}),("empty",{"_meta":{}}),("extension",{"_meta":{"org.demo/x":False}}),
    ("string",{"_meta":{"progressToken":"p"}}),("number",{"_meta":{"progressToken":-0.5}}),
    ("tokenFalse",{"_meta":{"progressToken":False}}),("tokenList",{"_meta":{"progressToken":[]}}),
    ("tokenNull",{"_meta":{"progressToken":None}}),("tokenObject",{"_meta":{"progressToken":{}}}),
    ("badMeta",{"_meta":False}),("badReason",{"reason":[]}),("other",{"requestId":"other"}),
    ("subscriptionText",{"_meta":{SUB:"stream"}}),("subscriptionNumber",{"_meta":{SUB:17}}),
    ("badSubscriptionBool",{"_meta":{SUB:False}}),("badSubscriptionList",{"_meta":{SUB:[]}}),
    ("badSubscriptionNull",{"_meta":{SUB:None}}),("badSubscriptionObject",{"_meta":{SUB:{}}}),
]
def run(binary,cap,rev,kind,fields):
    july=rev=="jul"
    meta={"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28",
        "io.modelcontextprotocol/clientCapabilities":{}}} if july else {}
    p=subprocess.Popen([binary,rev,"+RTS","-N"+cap],stdin=subprocess.PIPE,stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,text=True,encoding="utf-8")
    def send(method,params,id_=None):
        msg={"jsonrpc":"2.0","method":method,"params":params}
        if id_ is not None:
            msg["id"]=id_
        print(json.dumps(msg),file=p.stdin,flush=True)
    try:
        if not july:
            send("initialize",dict(protocolVersion="2025-11-25",capabilities={},
                       clientInfo={"name":"worker","version":"1"}),1)
            assert json.loads(p.stdout.readline())["result"]["protocolVersion"]=="2025-11-25"
            send("notifications/initialized",{})
        send("tools/call",dict(name="review",arguments={"step":"work"},**meta),"active")
        assert p.stderr.readline()=="waiting\n"
        send("notifications/cancelled",{"requestId":"active","reason":"stop",**fields})
        send("tools/list",meta,2)
        fence=json.loads(p.stdout.readline())
        assert fence["id"]==2 and fence["result"]["tools"][0]["name"]=="review",fence
        send("tools/call",dict(name="review",arguments={"step":"release"},**meta),3)
        out,diagnostic=p.communicate(timeout=4)
        assert p.returncode==0,diagnostic
        replies={r["id"]:r["result"]["content"][0]["text"] for r in map(json.loads,out.splitlines())}
        assert len(out.splitlines())==len(replies)
        interrupted=diagnostic=="interrupted\neffects=0\n"
        assert interrupted or diagnostic=="effects=1\n",diagnostic
        assert replies==({3:"resumed"} if interrupted else {"active":"applied",3:"resumed"}),replies
        baseline=kind not in ("badReason","badMeta","other")
        expected=baseline and not (july and kind.startswith("badSubscription"))
        assert interrupted==expected, (kind,rev,diagnostic)
        print(json.dumps(dict(profile=rev,variant=kind,params=fields,expectedStop=expected,
                interrupted=interrupted,activeReply=replies.get("active"),effect=int(not interrupted))))
    finally:
        if p.poll() is None:
            p.kill()
            p.wait()
for profile in ("nov","jul"):
    for case,params in forms:
        run(sys.argv[1],sys.argv[2],profile,case,params)
