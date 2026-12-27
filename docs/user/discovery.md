# How a host discovers and calls a tool

Suppose an application wants to read the RGB value of red. It can speak MCP
before it knows which tools a particular server offers. MCP acts as a
**meta-API** here. It gives the application a common way to ask what is
available, inspect an operation's declared inputs, and invoke it by name.

## Two processes, three roles

| Role | In the red example | Responsibility |
| --- | --- | --- |
| Host | The `caller` application | Starts the child process, owns its pipes, decides whether the read is allowed, and waits for the child to exit. |
| Client | Hekate code inside `caller` | Speaks MCP to the child over stdio, checks the advertised tool against the requested operation, and returns the result to the host. |
| Server | The `red` child process | Publishes the tool declaration, validates arguments, and runs the handler that returns `#ff0000`. |

Follow the [README quick start](../../README.md#try-a-read-only-tool) to build and
run both programs from an empty consumer directory. In the caller,
`readText "red" noArguments ()` describes what the application wants.
`withInteraction` opens a local interaction. The host claims its first choice
with `authorize`. Calling `execute` then drives discovery, bounded catalogue
selection and invocation. Use `withReviewed` when approval depends on seeing
the remote declaration first. This example trusts a local read. A host that needs human approval
can ask before authorizing. No language model is required.

In [Red.hs](../../examples/Red.hs), `display` describes the tool, `Host.publish`
attaches its handler, and `Host.serve` serves requests on stdin and stdout.
The module name `Hekate.Host` refers to library code. The running application
that manages the client connection plays the MCP host role.

See the [process boundaries and message sequence](../developer/architecture/diagrams/README.md) for both dates.

## Read the exchange

The quick start also runs an [independent Python client](../../examples/red.py).
It launches the same publisher and prints the JSON messages. Each run selects
one protocol date. First, look for the server's tools capability. On
**2025-11-25** it arrives in the reply to `initialize`, and the client sends
`notifications/initialized`. On **2026-07-28** the client uses `server/discover`
and attaches protocol version, client capabilities and client identity metadata
to individual requests.

The capability tells us the server supports tools. To learn *which* tools,
the client sends `tools/list`. Here are the November request and reply from
the driver, one JSON message per line.

```jsonl
{"jsonrpc":"2.0","method":"tools/list","params":{},"id":"list"}
{"id":"list","jsonrpc":"2.0","result":{"tools":[{"description":"Read the RGB value of red","inputSchema":{"additionalProperties":false,"properties":{},"required":[],"type":"object"},"name":"red"}]}}
```

The listing declares an empty object with no additional properties. A caller
can therefore supply `{}`. The description says what the operation is intended
to do. The schema alone cannot establish that the server is trustworthy or
that the host permits a call.

Now read the invocation. The MCP method is `tools/call`. The application tool
name, `red`, is a parameter. Match the response to the request by its
`"first"` ID.

```jsonl
{"jsonrpc":"2.0","method":"tools/call","params":{"name":"red","arguments":{}},"id":"first"}
{"id":"first","jsonrpc":"2.0","result":{"content":[{"text":"#ff0000","type":"text"}]}}
```

The Python client can inspect the listing directly. The public Haskell caller
starts with a known contract and asks Hekate to select a compatible declaration.
Seeing `tools/list` on the wire does not imply a public Haskell browse-all
operation. The host calls Hekate locally. Serving another MCP client would
require the application to publish a server endpoint of its own.

On each date, follow the driver past the first successful call. Passing
`{"extra":true}` produces a tool result with `isError: true`. Passing an array
as the arguments produces JSON-RPC error `-32602`. A final valid call returns
the colour on the same connection. Closing the child's stdin supplies EOF,
and the driver checks that the publisher exits successfully with no trailing
output.

See the [three operation maps](operations.md) for the application API, server
methods and messages handled by the client.
