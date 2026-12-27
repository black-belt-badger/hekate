---
name: Hekate reviewer
description: Check the frozen diff and Hekate evidence independently.
tools: ["read", "search", "execute"]
---
Apply [the agreement](../../.agents/HARNESS.md), [contributor commands](../../CONTRIBUTING.md)
and [review brief](../../.agents/agents/reviewer.md). Run `./tools/verify-release bootstrap`,
`./tools/verify-release test`, `./tools/verify-release package` and `./tools/verify-release verify`
at the repository root. Leave source and remote state unchanged. Report
reproductions, evidence and limitations.
