# Use Hekate

[API reference](api.md) · [Migrating imports](api.md#migrating-imports) · [Runnable examples](../../examples/README.md)

For a first reading, follow [how a host discovers and calls a tool](discovery.md).
Then use the [three operation maps](operations.md) to look up who can call what.

Start with [the read-only example](../../README.md#try-a-read-only-tool).
The caller launches the [red publisher](../../packages/hekate-server/examples/Red.hs). Look for
`#ff0000` on both dates and a successful child exit. The
[independent driver](../../packages/hekate-server/examples/red.py) also exercises invalid arguments
and a later successful call on the same connection.

| Task | Read next |
| --- | --- |
| Describe inputs and interpret output | [Definitions and projections](api.md#definitions-and-projections) and [Hekate.Shape](../../packages/hekate-shared/src/Hekate/Shape.hs) |
| Decide whether to invoke a tool | [Declaration review](api.md#initial-declaration-review) and [supervision](api.md#supervised-execution) |
| Publish a handler | [Publisher choices](api.md#publishers) and [Hekate.Server](../../packages/hekate-server/src/Hekate/Server.hs) |
| Recover after an interrupted write | [Deadlines, consent and receipt reconciliation](recovery.md) |
| Check whether an assignment took effect | [Triage walkthrough](../../examples/triage/README.md#try-it) and [settlement](api.md#diagnostics-and-settlement) |

Check [protocol scope](../../README.md#protocol-scope) before choosing a
transport. The [bounded models](../developer/formal/README.md#finite-quint-semantics)
run in the contributor verification suite. Using a library or running
Triage requires neither Quint nor TLC. For implementation questions follow [the call path](../developer/architecture/README.md).
