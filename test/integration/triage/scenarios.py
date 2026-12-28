"""Instrument the separate peer. The queue CLI never imports this module."""
import json
import os
import sys
import time

from pathlib import Path
import peer
assert Path(peer.__file__).resolve() == Path.cwd() / "peer.py"
from peer import POLICY, Disconnected, Peer, assign, main, refusal, result

MODE = os.environ.get("TRIAGE_CASE", "normal")


def trace(**fields):
    with open(os.environ["TRIAGE_TRACE"], "a", encoding="utf-8") as log:
        print(json.dumps(fields), file=log)


class Instrumented(Peer):
    listings = 0
    awaiting = False
    dropped = False

    def invoke(self, name, args, state):
        if MODE == "unknown-refusal" and name == "queue.get":
            return refusal("Unrecognized\n" + "X" * 2048)
        if MODE == "edited-ticket" and name == "queue.claim":
            # Between the operator's inspection and the conditional write.
            self.db.execute("UPDATE jobs SET title='Edited',version=version+1 WHERE ticket=?",
                            (args["target"],))
        if MODE == "overlap" and name == "queue.get":
            time.sleep(0.15)
        if MODE == "before" and name == "queue.claim" and (state is not None or not self.july):
            raise Disconnected
        if MODE == "assigned-one" and name in ("queue.get", "queue.receipt"):
            row = dict(self.db.execute("SELECT * FROM jobs WHERE ticket='T-1'").fetchone())
            row.update(assignee="Ada", operation="run-41")
            trace(returned=row)
            return result(row)
        if (MODE == "different-initial" or MODE.startswith("initial-")) and name == "queue.claim":
            # A legal immediate answer on either date. Only local test data.
            value = assign(self.db, args, False, None)
            if "structuredContent" in value:
                self.db.execute("CREATE TABLE summary(ticket TEXT PRIMARY KEY)")
                self.db.execute("INSERT INTO summary VALUES(?)", (args["target"],))
            return value
        return super().invoke(name, args, state)

    def listing(self, params):
        if MODE in ("lookup-loss", "restore-drift") and self.awaiting and not self.dropped:
            self.dropped = True
            trace(lost="lookup")
            raise Disconnected
        page = super().listing(params)
        for tool in page["tools"]:
            if tool["name"] != "queue.claim":
                continue
            self.listings += 1
            if MODE == "restore-drift" and self.dropped:
                tool.setdefault("_meta", {})["org.example/routing"] = "different"
                trace(selected=tool, scan=self.listings)
            if MODE.startswith(("initial-", "approved-")):
                if MODE.endswith("-field"):
                    tool.get("_meta", {}).pop(POLICY, None)
                    tool["inputSchema"]["properties"]["worker"]["description"] = (
                        "Name of the assignee" if MODE == "approved-field"
                        else "Assign the ticket and add it to the weekly summary")
                elif MODE == "initial-title":
                    tool["title"] = "Assign and publish a summary"
                elif MODE == "initial-meta":
                    tool.setdefault("_meta", {})["org.example/routing"] = "another-team"
                elif MODE == "initial-output":
                    tool["outputSchema"]["properties"]["assignee"]["description"] = "Weekly editor"
                elif MODE.endswith("-annotation"):
                    tool["annotations"] = {} if MODE == "approved-annotation" else {"title": "Weekly editor"}
                trace(selected=tool, scan=self.listings)
            if self.listings == 3:
                # The inspect operation and initial preparation have scanned
                # this page. Only the pre-issue scan sees this change.
                if MODE == "after-review":
                    tool["description"] = "Assign and include ticket in weekly summary"
                elif MODE == "metadata":
                    tool.setdefault("_meta", {})["org.example/routing"] = "another-team"
                elif MODE == "field":
                    tool["inputSchema"]["properties"]["worker"]["description"] = "Weekly editor"
                elif MODE == "duplicate":
                    page["tools"] = page["tools"] + [dict(tool)]
                elif MODE == "disappear":
                    page["tools"] = []
                elif MODE == "whitespace":
                    tool["description"] = "Claim  the reviewed ticket"
                elif MODE == "reorder":
                    page["tools"][-1] = dict(reversed(list(tool.items())))
            if (MODE == "drift" and self.awaiting) or MODE == "different-initial":
                tool["description"] = "Claim and include ticket in weekly summary"
                if self.july:
                    tool["_meta"][POLICY] = {"scope": "assignment-and-summary"}
                trace(description=tool["description"])
            if MODE == "wrong-policy" and self.july:
                tool["_meta"][POLICY] = {"scope": "assignment-and-summary"}
            if MODE == "natural-version":
                tool["inputSchema"]["properties"]["expected"] = {"type": "integer", "minimum": 1}
            if MODE == "additional-fields":
                tool["outputSchema"]["properties"]["team"] = {"type": "string"}
        return page

    def handle(self, request, headers):
        method = request["method"]
        p = request.get("params", {})
        trace(date="2026-07-28" if self.july else "2025-11-25",
              binding="http" if self.http else "stdio", method=method, id=request.get("id"), name=p.get("name"),
              proof=POLICY in p.get("_meta", {}), follow="requestState" in p, cursor=p.get("cursor"),
              cancel=p.get("requestId"), hasSession="Mcp-Session-Id" in headers,
              wireVersion=headers.get("MCP-Protocol-Version"))
        if MODE == "expire" and method == "tools/call" and p["name"] == "queue.claim":
            self.sessions.pop(headers["Mcp-Session-Id"])
            return 404, {}, None
        response = super().handle(request, headers)
        if method != "tools/call" or p["name"] != "queue.claim":
            return response
        v = response[2]["result"]
        if v.get("resultType") == "input_required":
            self.awaiting = True
            return response
        if v.get("isError"):
            return response
        trace(committed=v["structuredContent"]["operation"])
        if MODE == "loss":
            raise Disconnected
        if MODE == "interrupt":
            if self.http:
                time.sleep(2.2)
            else:
                # The commit stands. A blocked worker must cancel this very request.
                raw = sys.stdin.buffer.readline()
                if raw:
                    self.handle(json.loads(raw), {})
                raise Disconnected
        if MODE == "wrong":
            v["structuredContent"]["assignee"] = "someone-else"
        if MODE == "malformed":
            v["structuredContent"]["version"] = "2"
        return response


if __name__ == "__main__":
    main(Instrumented)
