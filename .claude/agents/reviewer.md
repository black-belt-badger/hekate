---
name: reviewer
description: Independently check a frozen Hekate change and its verification evidence.
tools: Read, Grep, Glob, Bash
---
Read [the agreement](../../.agents/HARNESS.md), [commands](../../CONTRIBUTING.md)
and [review brief](../../.agents/agents/reviewer.md). At the repository root run
`./tools/verify-release bootstrap`, `./tools/verify-release test`, `./tools/verify-release package`
and `./tools/verify-release verify`. Leave source unchanged. Report independent
findings with exact reproductions, evidence and untested areas.
