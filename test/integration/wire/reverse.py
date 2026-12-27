"""Send a ping from the server to a running quote client, between call and reply."""
import base64, json, subprocess, sys
if not __debug__:
    raise SystemExit("Python assertions must be enabled")

cases = {
    "none": None, "empty": {}, "emptyMeta": {"_meta": {}},
    "text": {"_meta": {"progressToken": ""}}, "fraction": {"_meta": {"progressToken": -0.5}},
    "opaque": {"_meta": {"org.example/notes": [42]}},
    "badNull": {"_meta": {"progressToken": None}}, "badList": {"_meta": {"progressToken": []}},
    "badObject": {"_meta": {"progressToken": {}}}, "badBool": {"_meta": {"progressToken": False}},
    "brokenMeta": {"_meta": None}, "extraParam": {"unknown": 1}
}
def shape(**fields):
    return dict(type="object", required=list(fields), properties=fields, additionalProperties=False)
limit = 9007199254740991
number = dict(type="integer", minimum=-limit, maximum=limit)
text = dict(type="string")
tool = dict(name="shop.quote", inputSchema=shape(units=number, region=text),
            outputSchema=shape(cents=number, currency=text))

def trial(peer, rev, http, case):
    jul = rev == "jul"
    caps = {"tools": {}}
    info = {"name":"reverse-check","version":"0"}
    reverse = dict(jsonrpc="2.0", method="ping", id="probe")
    if cases[case] is not None:
        reverse["params"] = cases[case]
    expected = dict(jsonrpc="2.0", id="probe", result={})
    with subprocess.Popen([peer,"http-client" if http else "client",rev],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, encoding="utf-8") as p:
        def send(**item):
            print(json.dumps(item), file=p.stdin, flush=True)
        def read():
            line = p.stdout.readline()
            assert line, (rev,http,case,p.stderr.read())
            return json.loads(line)
        stack = (["server/discover"] if jul else ["initialize","notifications/initialized"]) + ["tools/list","tools/call"]
        replied = []
        for method in stack:
            front = read()
            rpc = json.loads(front["body"]) if http else front
            assert rpc["method"] == method, rpc
            if http:
                ix = front["exchange"]
            if method == "notifications/initialized":
                if http:
                    send(exchange=ix, status=202,headers=[],body="")
                    assert read()=={"closed":ix}
                continue
            if method=="initialize":
                result=dict(protocolVersion="2025-11-25",capabilities=caps,serverInfo=info)
            elif method=="server/discover":
                result=dict(supportedVersions=["2026-07-28"],capabilities=caps)
            elif method=="tools/list":
                result=dict(tools=[tool])
            else:
                assert rpc["params"]["arguments"]=={"units":3,"region":"north"}
                result=dict(content=[dict(type="text",text="three")],structuredContent=dict(cents=750,currency="PLN"))
            if jul:
                result["resultType"]="complete"
                if method!="tools/call":
                    result.update(cacheScope="private",ttlMs=0)
            response = dict(jsonrpc="2.0",id=rpc["id"],result=result)
            if not http:
                if method=="tools/call":
                    # One write keeps the pending reply available even when July rejects the stream.
                    p.stdin.write(json.dumps(reverse)+"\n")
                send(**response)
            elif method!="tools/call":
                headers = [["Mcp-Session-Id","live"]] if method=="initialize" else []
                send(exchange=ix, status=200,headers=headers,body=json.dumps(response))
                assert read()=={"closed":ix}
            else:
                send(exchange=ix,status=200,headers=[],stream=True)
                assert read()=={"pull":ix}
                events="".join("data: "+json.dumps(x)+"\n\n" for x in [reverse,response])
                send(exchange=ix,chunk=base64.b64encode(events.encode()).decode())
                item=read()
                if "respond" in item:
                    assert item["respond"]==ix
                    replied.append(item["response"])
                    send(exchange=ix,status=202,headers=[])
                    assert read()=={"controlPull":ix}
                    send(exchange=ix,body="")
                    assert read()=={"controlClosed":ix}
                    send(exchange=ix,retired=True,control=True)
                    item=read()
                assert item=={"closed":ix}, item
        rc=p.wait(timeout=5)
        err=p.stderr.read()
        tail=[json.loads(line) for line in p.stdout]
        if http:
            assert not tail
        else:
            replied=tail
        good = case in ("none","empty","emptyMeta","text","fraction","opaque")
        expect_pong = good and not jul
        assert replied==([expected] if expect_pong else []), (replied,err)
        finished = not jul and (not http or expect_pong)
        assert (rc==0)==finished and ("accepted" in err)==finished, err
        if not finished:
            assert ("SSE unrelated message" if http else "terminal TransportLost") in err, err
        print(json.dumps(dict(profile=rev,binding="SSE" if http else "stdio",case=case,
            params=cases[case],pong=replied,expectedPong=expect_pong,
            quoteAccepted=finished)))
for rev in ("nov","jul"):
    for http in (False,True):
        for case in cases:
            trial(sys.argv[1],rev,http,case)
