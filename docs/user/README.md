# Use Hekate

For a first reading, follow [how a host discovers and calls a tool](discovery.md).
Then use the [three operation maps](operations.md) to look up who can call what.

Start with [the read-only example](../../README.md#try-a-read-only-tool).
The caller launches the [red publisher](../../examples/Red.hs). Look for
`#ff0000` on both dates and a successful child exit. The
[independent driver](../../examples/red.py) also exercises invalid arguments
and a later successful call on the same connection.

| Task | Read next |
| --- | --- |
| Describe inputs and interpret output | [Definitions and projections](../../API.md#definitions-and-projections) and [Hekate.Shape](../../src/Hekate/Shape.hs) |
| Decide whether to invoke a tool | [Declaration review](../../API.md#initial-declaration-review) and [supervision](../../API.md#supervised-execution) |
| Publish a handler | [Publisher choices](../../API.md#publishers) and [Hekate.Host](../../src/Hekate/Host.hs) |
| Recover after an interrupted write | [Deadlines, consent and receipt reconciliation](recovery.md) |
| Check whether an assignment took effect | [Triage walkthrough](https://github.com/black-belt-badger/hekate/blob/65e923c3bfdaef0e40eb18c276f81f4fa1e277e6/triage/README.md#try-it) and [settlement](../../API.md#diagnostics-and-settlement) |

Check [protocol scope](../../README.md#protocol-scope) before choosing a
transport. For implementation questions follow [the call path](../developer/architecture/README.md).
