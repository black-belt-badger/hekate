# Develop Hekate

[Run the models](../../CONTRIBUTING.md#run-the-models)

Use [contributor setup](../../CONTRIBUTING.md) to reproduce the build.
Follow [the call path](architecture/README.md) to find the owner of a change.
Read the [revision policy](runtime.md#revision-policy) before changing
wire behavior. Use the [formal models](formal/README.md) for the assumptions
behind concurrency and recovery claims.

Trace each affected claim to the [verification map](verification.md).
For a public API change, inspect the installed consumer as well as the
source tests. For a documentation change, follow the [placement and review
guide](../agents.md). Record the tested revision in the
[independent review](../../.agents/agents/reviewer.md).
