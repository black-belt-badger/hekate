# Follow a tool call

The [caller](../../../README.md#try-a-read-only-tool) is the host application.
It starts the server process, connects its pipes and makes the approval
decision. The library module [Hekate.Host](../../../src/Hekate/Host.hs)
provides both connection adapters and publisher constructors.

1. In the [public API](../../../src/Hekate.hs), follow the README's
   `readText`, `withInteraction`, `authorize` and `execute` calls. Creating
   the request fixes the name, argument shape and text projection. The host
   owns the decision to grant the work.
2. In the [client](../../../src/Hekate/Client.hs), `prepareDisplay` builds
   the step. When it runs, `conduct` packs the arguments and `startProfile`
   selects November initialization or July discovery. Catalogue resolution
   sends `tools/list`, checks compatibility and sends `tools/call` for red.
   The [attempt layer](../../../src/Hekate/Attempt.hs) records progress and
   release even when an interruption makes the outcome uncertain.
3. Across the pipe, `serveProfile` in the [stdio adapter](../../../src/Hekate/Stdio.hs)
   routes the incoming frame. The [server](../../../src/Hekate/Server.hs)
   validates the envelope, tool name and argument record before invoking
   the [red handler](../../../examples/Red.hs). The handler chooses the
   colour. Hekate encodes the returned text blocks and echoes the request ID.
4. Back in the client, the stdio reader matches the response ID to the
   pending call. The caller reads the accepted blocks and checks cleanup.
   Closing stdin delivers EOF. The server drains admitted jobs and returns,
   and the host waits for the child's process status.
   [Runtime cleanup rules](../../../RUNTIME.md#drivers-and-cleanup)

## Where this stdio trace stops

Triage's HTTP helper accepts JSON responses and reports server-sent events
as a media failure. Use the [transport scope](../../../README.md#protocol-scope)
when choosing an adapter. On July, a Hekate interactive publisher omits
optional server identity from interim state-only `input_required` results.
Red finishes immediately, so its successful July response cannot demonstrate
interim identity. [July metadata policy](../../../RUNTIME.md#july-interim-response-metadata)

See the [C4 and sequence diagrams](diagrams/README.md) for the process boundary and dated wire exchanges.
