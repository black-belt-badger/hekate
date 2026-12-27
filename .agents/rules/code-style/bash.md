# Bash and verification

Use Bash with `set -euo pipefail`, quoted paths, argument arrays, fresh
directories and cleanup traps scoped to owned files. Use an explicit deadline
for external programs and wait for every child. Check intended diagnostics
as well as return codes for negative controls. Collect evidence outside the
source tree and include the revision, commands and unmet prerequisites in the
handoff. Never count a timeout, build error or skipped check as success.
See [contributing](../../../CONTRIBUTING.md) and the [review brief](../../agents/reviewer.md).
