# Working together on Hekate

Keep changes small enough to review against a named issue and revision. Before
editing, use the issue's **Development** panel to create or reuse the linked
branch. Include the issue number in its name. Check the link on GitHub and
report the working directory and linked branch when using multiple worktrees.
A branch name or a closing keyword alone does not establish that link.

Read the [decisions](present.md), [API](../docs/user/api.md) and [runtime policy](../docs/developer/runtime.md)
for the affected boundary. Preserve the import tag, [provenance](../README.md#acknowledgement)
and both BSD notices. Use synthetic data. Keep credentials, private trackers,
personal paths and unrelated repositories out of the change and its evidence.
Explain any retired check, show its successor and report every gap. Propose
behavior changes explicitly. A human reviews the PR and decides merge and
release separately. Leave automatic merging off.

## Keep guidance current

Read [present](present.md) before choosing a design. Record superseded decisions
in [past](past.md) with their issue or revision. Put proposals in
[future](future.md) until the owner adopts them. Update the affected guide,
example and check with a behavior change. Keep agent instructions in this
directory and route each client through the [agent index](../docs/agents.md).

Use the [Haskell](rules/code-style/Haskell.md) and [Bash](rules/code-style/bash.md)
rules. From the root, run `bash .agents/commands/check-patch.sh` for whitespace
and local guidance checks. Use the [contributor commands](../CONTRIBUTING.md)
for builds, tests, archive checks and full verification. Use a fresh evidence
directory and the [reviewer brief](agents/reviewer.md) for independent review.
