# Agent setup and documentation workflow

Begin with the [shared setup](../.agents/README.md), [working agreement](../.agents/HARNESS.md)
and [current decisions](../.agents/present.md). Use the numbered branch linked
through the issue’s Development panel. Follow [contributor setup](../CONTRIBUTING.md)
for prerequisites and executable checks.

| Client | Instructions | Review or check |
| --- | --- | --- |
| Codex | [AGENTS.md](../AGENTS.md) | [Reviewer](../.codex/agents/reviewer.toml) |
| Claude Code | [CLAUDE.md](../CLAUDE.md) | [Reviewer](../.claude/agents/reviewer.md) |
| Gemini CLI | [GEMINI.md](../GEMINI.md) | [Check command](../.gemini/commands/check.toml) |
| Copilot | [Instructions](../.github/copilot-instructions.md) | [Reviewer](../.github/agents/reviewer.agent.md) |

## Where to write

- Keep the first runnable example in the [README](../README.md). The package
  check requires exactly one fenced Haskell block and one fenced Bash block
  before the “First call through Triage” heading. Put longer walkthroughs
  in [docs/user](user/README.md) and link them from the user index.
- Put development and verification notes in [docs/developer](developer/README.md).
  Put ownership and implementation explanations in [architecture](developer/architecture/README.md).
  Follow the [diagram conventions](developer/architecture/diagrams/README.md).
- Maintain the [API reference](user/api.md) and [runtime policy](developer/runtime.md)
  alongside code changes. Link to the authoritative rule from tutorials.
  Label historical claims with their revision.
- Add a route from the [documentation index](README.md) and update the
  corresponding explicit inventory when adding a consumer document.

## Before handoff

Run `bash .agents/commands/check-patch.sh` from the root with the [contributor prerequisites](../CONTRIBUTING.md). Check example output and rendered figures separately. Run the
[package checks](../CONTRIBUTING.md) for changes to the quick start or
distribution. Follow the [review brief](../.agents/agents/reviewer.md).
Record live client observations separately from configuration parsing.
