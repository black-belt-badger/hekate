# Red lookup in three views

The same local lookup runs on **2025-11-25** and **2026-07-28**. Start with
the [runnable example](../../../../README.md#try-a-read-only-tool).

## Who uses the system?

![C4 context showing a command-line user running the local colour lookup](red-context.svg)

The user asks for a colour and reads the result. Both programs belong to
that one lookup system. [Context source](red-context.puml) · [Open SVG](red-context.svg)

## Where does MCP cross a process boundary?

![C4 containers showing the caller process, its embedded client, and the red child server connected by stdio](red-containers.svg)

The caller owns the pipes and the decision to read. Hekate's client runs
inside that process. The red handler runs in the child. Both dates use the
same two processes. [Container source](red-containers.puml) · [Open SVG](red-containers.svg)

## Which messages cross the pipes?

![Sequence showing the November initialization and July discovery alternatives, followed by listing, five calls, EOF and child exit](red-sequence.svg)

For this view the independent Python driver takes the caller's place so
that each JSON message is visible. The bracketed labels are the driver's
request IDs. November pairs once and sends a readiness notification. July
discovers the server and sends dated metadata with each request. On either
connection the driver lists the declaration, invokes red twice, receives a
tool refusal and a protocol error, then succeeds again. Closing stdin gives
the child EOF. The final arrow records the driver's observation of process
exit. [Sequence source](red-sequence.puml) · [Open SVG](red-sequence.svg)

## Reproduce the figures

From the repository root, run `./tools/render-diagrams.sh` with Docker
available. The first run needs registry access for the pinned Linux amd64
image. Its digest fixes PlantUML 1.2025.10, Graphviz, fonts and the built-in
C4 library. PlantUML resolves the C4 includes inside the image. Rendering
runs with networking disabled. Use `./tools/render-diagrams.sh --check`
to compare a fresh rendering with all three checked-in SVGs byte for byte.

Run `./tools/verify-release package` and open `quick-start.log` in the printed
evidence directory. In each dated trace, follow the ID from the first request
to its response. Compare the order of the remaining IDs with the sequence
and check the driver's clean EOF assertion. The two Haskell caller results
record the value and child exit status separately. See the [driver](../../../../packages/hekate-server/examples/red.py)
and [renderer](../../../../tools/render-diagrams.sh).

## Adding a view

Choose the view by the question. A C4 context view identifies users and
systems. The container view shows running programs and their connections.
A sequence view explains message order. Label each participant by its role
and keep module names in the implementation discussion.

Store a PlantUML source and its matching SVG here with the same basename.
Use pinned tooling and local includes, document the render command with the
first diagram, and link both files from the explanation. Give the image
meaningful alternative text. Include a short text equivalent and the relevant
protocol date. Review the rendered result against an executable trace.
