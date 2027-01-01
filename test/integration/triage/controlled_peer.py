#!/usr/bin/env python3
"""Consume the packaged queue implementation, changing only one observable at a time."""
from scenarios import Peer, main, POLICY
import json, os, sys

mode=os.environ["MODE"]
def log(**fields):
    with open(os.environ["EVENTS"],"a") as f:
        print(json.dumps(fields),file=f)

class Queue(Peer):
    pages=0
    def listing(self,p):
        page=super().listing(p)
        for t in page["tools"]:
            if t["name"]!="queue.claim": continue
            self.pages+=1
            if mode=="no-agreement":
                t.pop("_meta",None)
            if mode=="all-approved" or mode=="late-approved" and self.pages>=3:
                t["_meta"]={POLICY:{"scope":"assignment-only"}}
                t["annotations"]={}
                t["inputSchema"]["properties"]["worker"]["description"]="Name of the assignee"
            if mode=="keys":
                t["x/y~review"]={"team":"other"}
            if mode=="combined":
                t["annotations"]={}
                t["inputSchema"]["properties"]["worker"]["description"]="Name of the assignee"
                t["outputSchema"]["properties"]["title"]["description"]="Weekly summary"
            if mode=="required":
                t["inputSchema"]["required"]=list(reversed(t["inputSchema"]["required"]))
            if mode=="nested-title":
                t["outputSchema"]["properties"]["operation"]["title"]="Confirmation code"
            log(scan=self.pages,selected=t)
        return page
    def handle(self,request,headers):
        p=request.get("params",{})
        if request["method"]=="tools/call":
            log(called=p["name"],follow="requestState" in p,proof=POLICY in p.get("_meta",{}))
        return super().handle(request,headers)

if __name__=="__main__":
    main(Queue)
    if mode=="unhappy-exit": sys.exit(7)
