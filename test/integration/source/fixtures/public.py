"""Relay between two separate installed-package consumers with a transcript per order."""
import json,subprocess
for mode in ("exact","extra","short","currency","initial"):
  with subprocess.Popen(["./public",mode],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE) as server, subprocess.Popen(["./public","client"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE) as client:
    log=[]
    for frame in client.stdout:
      request=json.loads(frame)
      server.stdin.write(frame)
      server.stdin.flush()
      response=server.stdout.readline()
      reply=json.loads(response)
      assert reply["id"]==request["id"]
      log.append(dict(request=request,response=reply))
      client.stdin.write(response)
      client.stdin.flush()
    server.stdin.close()
    c=client.wait(timeout=6)
    s=server.wait(timeout=6)
    out=client.stderr.read().decode().strip()
    effect=server.stderr.read().decode().strip()
    assert c==s==0,(c,s,out,effect)
    print(json.dumps(dict(mode=mode,client=out,server=effect,frames=log)),flush=True)
    assert len(log)==(3 if mode=="initial" else 5)
    assert effect=="effects 1"
    assert out.splitlines()==["review 0 750"]+([] if mode=="initial" else ["review 1 750"])+["accepted 750" if mode in ["exact","initial"] else "reconcile"]
    calls=[x for x in log if x["request"]["method"]=="tools/call"]
    for row in calls:
        params=row["request"]["params"]
        assert params["_meta"]["org.example/quote"]==dict(region="north",units=3,total=750,terms=dict(revision="v1",unit="item",minorUnits=250,currency="PLN"))
        assert params["arguments"]==dict(region="north",units=3)
    assert "requestState" not in calls[0]["request"]["params"]
    if mode!="initial":
        assert calls[0]["request"]["id"]!=calls[1]["request"]["id"]
        assert calls[0]["response"]["result"]["requestState"]==calls[1]["request"]["params"]["requestState"]
    money=calls[-1]["response"]["result"]["structuredContent"]
    assert money==dict(cents={"extra":751,"short":749}.get(mode,750),currency="different" if mode=="currency" else "PLN")
print("PASS five independent installed checkout conversations")
