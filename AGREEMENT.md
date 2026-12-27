# Working together on Hekate

Keep changes small enough to review against a named issue and revision. Before
editing, use the issue's **Development** panel to create or reuse the linked
branch. Include the issue number in its name. Check the link on GitHub and
report the working directory and linked branch when using multiple worktrees.
A branch name or a closing keyword alone does not establish that link.

Read the [decisions](DECISIONS.md), [API](API.md) and [runtime policy](RUNTIME.md)
for the affected boundary. Preserve the import tag, [provenance](PROVENANCE.md)
and both BSD notices. Use synthetic data. Keep credentials, private trackers,
personal paths and unrelated repositories out of the change and its evidence.
Explain any retired check, show its successor and report every gap. Propose
behavior changes explicitly. A human reviews the PR and decides merge and
release separately. Leave automatic merging off.

## Haskell

Keep the three public modules small. Put wire policy behind them. Treat
Triage as an external consumer. Add dependencies to the appropriate
`package.yaml` and commit both generated metadata and snapshot lock changes.
Keep `-Wall -Werror` in development. Use explicit signatures and total error
handling at public boundaries. Test both protocol dates. Preserve the
difference between local permission, possible issue, peer evidence, domain
settlement and final cleanup. Bound IO, join owned workers, and retain the
first exception and any already observed answer. Give each fix a failing
witness and a green control through the public boundary where practical.

## Bash and verification

Use Bash with `set -euo pipefail`, quoted paths, argument arrays, fresh
directories and cleanup traps scoped to owned files. Use an explicit deadline
for external programs and wait for every child. Check intended diagnostics
as well as return codes for negative controls. Collect evidence outside the
source tree and include the revision, commands and unmet prerequisites in the
handoff. Never count a timeout, build error or skipped check as success.
See [contributing](CONTRIBUTING.md) and the [review brief](REVIEWER.md).
