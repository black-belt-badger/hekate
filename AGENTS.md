# Codex and repository instructions

Start with the [agent index](docs/agents.md) for shared rules and documentation placement.

Follow [the working agreement](AGREEMENT.md), [decisions](DECISIONS.md)
and [contributor setup](CONTRIBUTING.md). Use the native issue Development
link before editing and verify the numbered branch. Keep Triage external.
Run `./scripts/hekate bootstrap`, `./scripts/hekate test`,
`./scripts/hekate package` and `./scripts/hekate verify` at the repository root.
Report failing and skipped checks with their evidence paths. Leave merge and
release to the owner.

For independent review use the [reviewer entry](.codex/agents/reviewer.toml)
and [review brief](REVIEWER.md). Other client instructions live in
[Claude](CLAUDE.md), [Gemini](GEMINI.md) and [Copilot](.github/copilot-instructions.md).
