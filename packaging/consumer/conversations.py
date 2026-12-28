"""Independent executables, full frames, no imported application code."""
import json,subprocess
for mode in ("initial","single","exact","triple","extra","short","currency","refusal","decline","display-nov","display-jul"):
  pipes=dict(stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
  with subprocess.Popen(["./seller",mode],**pipes) as server, subprocess.Popen(["./buyer",mode],**pipes) as client:
    log=[]
    for frame in client.stdout:
      request=json.loads(frame)
      server.stdin.write(frame)
      server.stdin.flush()
      if "id" not in request:
        assert request["method"]=="notifications/initialized"
        log.append(dict(request=request))
        continue
      response=server.stdout.readline()
      reply=json.loads(response)
      assert reply["id"]==request["id"]
      log.append(dict(request=request,response=reply))
      client.stdin.write(response)
      client.stdin.flush()
    server.stdin.close()
    c,s=client.wait(timeout=6),server.wait(timeout=6)
    out=client.stderr.read().decode().strip()
    effect=server.stderr.read().decode().strip()
    assert c==s==0,(mode,c,s,out,effect)
    print(json.dumps(dict(mode=mode,client=out,server=effect,frames=log)),flush=True)
    ids=[x["request"]["id"] for x in log if "id" in x["request"]]
    assert len(set(ids))==len(ids)
    assert effect==("effects 0" if mode in ["decline","refusal"] else "effects 1")
    calls=[x for x in log if x["request"]["method"]=="tools/call"]
    if mode.startswith("display"):
        assert len(log)==(4 if mode=="display-nov" else 3) and out=="displayed"
        assert len(calls)==1 and calls[0]["request"]["params"]["arguments"]=={}
        result=calls[0]["response"]["result"]
        assert "structuredContent" not in result and result["content"]==[dict(type="text",text="open 9–5")]
        continue
    rounds={"initial":0,"refusal":0,"single":1,"triple":3}.get(mode,2)
    assert len(calls)==rounds+1-(mode=="decline") and len(log)==1+2*len(calls)
    final={"decline":"declined","refusal":"seller refused"}.get(mode,"reconcile" if mode in ["extra","short","currency"] else "confirmed 750")
    assert out.splitlines()==[f"review {n} 750" for n in range(rounds+1)]+[final]
    tokens=[]
    for i,row in enumerate(calls):
        params=row["request"]["params"]
        assert params["_meta"]["org.example/quote"]==dict(region="north",units=3,total=750,terms=dict(revision="v1",unit="item",minorUnits=250,currency="PLN"))
        assert params["arguments"]==dict(region="north",units=3)
        if i: assert params["requestState"]==tokens[-1]
        else: assert "requestState" not in params
        result=row["response"]["result"]
        if i<rounds:
            assert result["resultType"]=="input_required" and result["requestState"] not in tokens
            tokens.append(result["requestState"])
    if mode=="refusal": assert result["isError"] is True
    elif mode!="decline":
        assert result["structuredContent"]==dict(cents={"extra":751,"short":749}.get(mode,750),currency="USD" if mode=="currency" else "PLN")
print("PASS eleven independent installed conversations")
