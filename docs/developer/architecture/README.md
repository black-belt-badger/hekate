# Follow a tool call

The [caller](../../../README.md#try-a-read-only-tool) is the host application.
It starts the server process, connects its pipes and makes the approval
decision. The library module [Hekate.Host](../../../src/Hekate/Host.hs)
provides both connection adapters and publisher constructors.

1. Find the application’s request and authorization in [Hekate](../../../src/Hekate.hs).
2. Follow catalogue selection and invocation in the [client](../../../src/Hekate/Client.hs).
   The [attempt layer](../../../src/Hekate/Attempt.hs) tracks what might have
   reached the peer and how the exchange was released.
3. Cross the process boundary in [stdio](../../../src/Hekate/Stdio.hs).
   The [server](../../../src/Hekate/Server.hs) checks the message and arguments
   before handing control to the [published handler](../../../examples/Red.hs).
4. Follow the answer back to the caller. Inspect [cleanup](../../../RUNTIME.md#drivers-and-cleanup)
   separately from the tool result.

See the [C4 and sequence diagrams](diagrams/README.md) for the process boundary and dated wire exchanges.
