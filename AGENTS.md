# Codex and repository instructions

Start with the [agent index](docs/agents.md) for shared rules and documentation placement.

Follow the [Haskell working agreement v1](.agents/workflow-v1.md),
[Hekate working agreement](.agents/HARNESS.md), [decisions](.agents/present.md)
and [contributor setup](CONTRIBUTING.md). Use the native issue Development
link before editing and verify the numbered branch. Keep Triage external.
Run `./tools/verify-release bootstrap`, `./tools/verify-release test`,
`./tools/verify-release package` and `./tools/verify-release verify` at the repository root.
Report failing and skipped checks with their evidence paths. Leave merge and
release to the owner.

For independent review use the [reviewer entry](.codex/agents/reviewer.toml)
and [review brief](.agents/agents/reviewer.md). Other client instructions live in
[Claude](CLAUDE.md), [Gemini](GEMINI.md) and [Copilot](.github/copilot-instructions.md).
