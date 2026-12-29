# Who can call what?

In the [red example](discovery.md) the host launches a publisher and reads
`#ff0000`. Use the first map while writing the application, the second while
implementing a client of the publisher, and the third while deciding what an
incoming message can make the host do.

## 1. Haskell operations available to the application

| Task and public entry points | Inputs, result and boundary |
| --- | --- |
| Describe values with `Hekate.Shape` | `noArguments` describes the unit input for red. Build named products with `textField`, `numberField`, `combine`, `convert` or `record`. `portable` checks the integer range and `integer` extracts the value. `schema`, `pack` and `unpackAt` describe, encode and validate locally. Closed records reject extra fields. [Record construction](../../packages/hekate-client/examples/Checkout.hs) |
| Define a tool with `Hekate.Shared` and a request with `Hekate.Client` | `display` and `structured` validate names and records and yield a definition or an error. `request` combines a definition, arguments and a result decoder. `readText "red" noArguments ()` builds a consumer request for text. `vendorKey` and `requiring` add a private agreement when needed. These are local constructors. [Text request](../../packages/hekate-client/examples/Buyer.hs) |
| Open and scope a client | Give `Hekate.Client.stdio` a revision and the child's output/input handles. Pass the connection and `standardSettings` to `withClient` to obtain a scoped client and a cleanup result. `deadlineAfter` sets the interaction cutoff. `newContext`, `usingContext` and `rotate` manage the caller's context when its identity changes. The host owns the child. [Caller setup](../../README.md#try-a-read-only-tool) |
| Start or review a request | `withInteraction` takes the client, deadline, request and local callback. A deadline or clock failure can prevent entry. Its first choice in red has no remote declaration attached. `withReviewed` first performs wire discovery and catalogue selection and supplies a `Declaration` or `ReviewFailure`. Inspect `toolDeclaration` for the exact advertised terms. [Declaration checks](../../test/integration/public/ApprovalBinding.hs) |
| Decide and execute | `snapshot` reads state. Inspect a choice with `generation`, `choiceEpoch` and `proposal`. `refuse` declines locally. `authorize` claims the current choice and may return no work. `execute` drives the authorized attempt, including lookup and the wire call when admitted. `Updated` means inspect the next snapshot for the outcome. A claim can also be contended or superseded. [Caller decisions](../../packages/hekate-client/examples/Buyer.hs) |
| Supervise or observe | `newSupervisor` and `supervise` coordinate review and execution with local decision and notification callbacks. `watch`, `snapshotAndWatch`, `observe` and `roundIndex` track a round. Use history, receipts and `effectEvidence` to interpret a possibly issued call. `completion` supplies a ticket for `awaitCompletion`; `awaitCleanup` resolves a pending cleanup. A cleanup failure can coexist with an accepted answer. [Supervised callbacks](../../packaging/consumer/Callbacks.hs) |
| Publish with `Hekate.Server` | `publish` takes the dated definition and handler and returns a service or construction error. Red's handler returns `Return ["#ff0000"]`. `Refuse` yields a tool error. `publishInteractive` and `publishChecked` support July stateful rounds, including `AskAgain`. `serve` runs the service on handles. `exchange` exposes its frame adapter, `onValidated` adds a local hook and `expireSession` changes service session state. [Red publisher](../../packages/hekate-server/examples/Red.hs) |
| Supply a transport or inspect its lifetime | `stdioObserved` also returns a monitor for `awaitReader` and `controlFailure`. `connection`, `httpConnection`, `httpSessionConnection` and `fixture` adapt application-supplied exchanges. HTTP adapters own response bodies and release actions. `httpSessionConnection` supplies the disposal callback with the last accepted, unexpired November session ID when available, even after interrupted readiness. July and sessionless connections supply `Nothing`. [HTTP session cleanup](api.md#http-session-cleanup) A transport or body failure can leave the remote effect uncertain. [HTTP adapter checks](../../test/integration/public/Handoff.hs) |

Run the [README caller](../../README.md#try-a-read-only-tool) and
[Red.hs](../../packages/hekate-server/examples/Red.hs) for the basic path. For the other families see
the [purchase workflow](../../packages/hekate-client/examples/Checkout.hs), [long-lived November stdio test fixture](../../test/integration/wire/Driver.hs),
[callback checks](../../packaging/consumer/Callbacks.hs) and [API reference](api.md).

## 2. What a remote client can ask the Hekate server

Each row travels **client → server**. A request has an ID, which the server
echoes in its response. A notification has no ID or JSON-RPC response.
These are Hekate's dated tools profiles over stdio.

| Operation | 2025-11-25 | 2026-07-28 |
| --- | --- | --- |
| Discover server capabilities | From a cold connection send `initialize` with version, capabilities and client info. Read the selected version and tools capability, then send `notifications/initialized` to activate the pairing. | Send `server/discover` for supported versions and capabilities. The driver includes protocol version, client capabilities and identity in request metadata on discovery, list and call. No initialization handshake. |
| Inspect tool declarations | After activation send `tools/list`. Inspect the name, input schema and any declared output schema in the reply. | Use the same method with dated metadata. Both red listings contain one tool with an empty closed object as input. The publisher rejects a supplied cursor. There is no separate schema-fetch method. |
| Invoke the tool | Send `tools/call` with name `red` and arguments `{}`. Read text content from the result. | Same method and arguments, with request metadata. Red returns `resultType: "complete"` and the same text. |
| Interpret a failed call | An extra object field produces a tool result with `isError: true`. An array for arguments produces JSON-RPC error `-32602`. | Both cases behave the same. A subsequent valid call succeeds on that connection. |
| Continue a round | The November publisher rejects `requestState`. | An interactive publisher may return `input_required` and a state string. A new approved `tools/call` carries `requestState`. Hekate supports state-only continuation. Red completes immediately. |
| Check liveness | A valid `ping` during startup after initialization or on an active pairing receives an empty result. | The publisher has no `ping` method. A well-formed dated request receives `-32601`. |
| Cancel an active stdio job | Send `notifications/cancelled` with the request ID. Unknown or invalid cancellations are ignored. | Same direction and matching rule. A supplied subscription ID must also be valid. Cancellation cannot undo an effect that already happened. |

The [server dispatcher](../../packages/hekate-server/src/Hekate/Server/Engine.hs) and
[stdio job reader](../../packages/hekate-server/src/Hekate/Server/Stdio.hs) implement these boundaries.
Resources, prompts and task execution are outside this publisher's profile.

## 3. What the client handles from its peer

| Server → client on stdio | 2025-11-25 | 2026-07-28 |
| --- | --- | --- |
| Response to an outstanding request | The reader correlates the ID, delivers the result or error to the waiting operation, and ignores late or unrelated replies. For red the client receives an initialization reply, a listing and call results. | Same correlation. Red supplies a discovery reply, a listing and completed calls. An interactive tool's continuation offer arrives inside a response and requires a new local decision. |
| Server-initiated request with an ID | The reader answers a valid reverse `ping` with an empty result carrying the same ID. Invalid ping parameters produce no pong. Other reverse methods fail the reader. | Reverse requests, including `ping`, fail the reader. The client exposes no peer-callable business methods. |
| Notification without an ID | The stdio client ignores incoming method notifications. They do not invoke application callbacks. | Same behavior. The cancellation in map 2 travels in the opposite direction. |
| EOF | The reader stops and wakes an outstanding waiter. The host observes the operation and cleanup and owns process shutdown. | Same behavior. EOF is a transport event. |

The [reverse-request probe](../../test/integration/wire/reverse.py) exercises peer traffic
beyond red's ordinary exchange. For HTTP response streams, see the
[adapter rules](../developer/runtime.md#response-ownership). The application's
review callbacks, handler and watches are local Haskell operations.

To offer a colour lookup to another application, the host could explicitly
publish a second server. Its handler would accept the downstream request,
authorize its own upstream read, then translate the result or failure into
a downstream reply. The forwarding host would own the upstream deadline,
connection and cleanup. A caller's permission to contact the forwarding
server would not by itself authorize an upstream call.

## Check the dated exchanges

Run the [quick start](../../README.md#try-a-read-only-tool). The Haskell caller
prints one successful result per date. The independent [wire driver](../../packages/hekate-server/examples/red.py)
prints the messages. Locate these request IDs in its output.

| ID | November trace | July trace |
| --- | --- | --- |
| `hello` or `discover` | `hello` matches the initialization response. The following readiness notification has no ID. | `discover` matches the discovery response listing the July date. |
| `list` | The single declaration is named `red`. | The declaration again specifies `additionalProperties: false`. |
| `first` | The tool content is a text block containing `#ff0000`. | The tool content is identical and the publisher marks the result complete. |
| `extra`, `array`, `recovered` | Tool refusal, protocol error, then successful read. | The same three outcomes occur before clean EOF. |
