# The first client in the normal scenario performs a serialized inspection
# before the claim. The peer log records ingress and the client receipts
# confirm the matching replies. Project only this inspection.
def check(ok; message): if ok then . else error(message) end;

.clients[0] as $client
| $client[0] as $inspect
| check(
    .case == "normal" and .date == $protocol and .transport == "stdio"
    and $client[-2].outcome == "claimed" and $client[-1] == {"cleanup":"Clean"}
    and $inspect.step == "inspect" and $inspect.phase == "Complete"
    and $inspect.evidence == "Correlated";
    "Expected a successful installed Triage stdio inspection and clean exit")
| .peer[:($inspect.receipts|length)] as $requests
| check(
    ($requests|map(.method)) == $inspect.methods
    and ($requests|map(.id)) == ($inspect.receipts|map(.id))
    and ($requests[-1]|.method == "tools/call" and .name == "queue.get")
    and all($requests[]; .date == $protocol and .binding == "stdio")
    and all($inspect.receipts[]; .release == "Released"
      and (if .id == null then .purpose == "Ready" else .evidence == "Correlated" end));
    "Peer observations and released client receipts disagree")
| {
    scenario:$run, binding:"stdio", protocol:$protocol, outcome:"passed",
    producer:"test/integration/triage/exercise.py",
    participants:["triage","controlled-queue-peer"],
    tracks:[{id:"inspection", events:(
      [$requests | to_entries[] | .key as $index | .value as $request
        | ("inspection-" + (($index + 1)|tostring)) as $ref
        | if $request.id == null then
            {ref:$ref,kind:"notification",from:"triage",to:"controlled-queue-peer",method:$request.method}
          else
            {ref:($ref+"-request"),kind:"request",from:"triage",to:"controlled-queue-peer",
             method:$request.method,correlation:($request.id|tostring)},
            {ref:($ref+"-reply"),kind:"reply",from:"controlled-queue-peer",to:"triage",
             correlation:($request.id|tostring)}
          end]
      + [{ref:"peer-exit",kind:"exit",from:"controlled-queue-peer"},
         {ref:"cli-exit",kind:"exit",from:"triage"}])
    }]
  }
