#!/usr/bin/env python3
"""A truthful tracing peer, or a peer giving the same altered assignment on every read."""
from scenarios import Peer, main, POLICY
import json, os

class Queue(Peer):
    def handle(self,request,headers):
        status,heads,body=super().handle(request,headers)
        if request["method"]=="tools/call":
            params=request["params"]
            tool=params["name"]
            value=body["result"]
            row=value.get("structuredContent")
            mode=os.environ["SHAPE"]
            if row and row["operation"]:
                if mode=="title": row["title"]="Different plan"
                if mode=="revision": row["version"]=3
                if mode=="base": row["version"]=1
                if mode=="other-worker": row["assignee"]="Bea"
                value["content"]=[{"type":"text","text":json.dumps(row)}]
            with open(os.environ["CALLS"],"a") as f:
                print(json.dumps(dict(tool=tool,args=params.get("arguments"),
                      proof=POLICY in params.get("_meta",{}),row=row)),file=f)
        return status,heads,body

if __name__=="__main__": main(Queue)
