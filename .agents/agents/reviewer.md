# Independent review

1. Freeze the issue text and acceptance criteria, PR head, target base, tested
   merge SHA if different, `import-v14.14^{commit}`, diff, lock, tool versions,
   worker counts and evidence digests. Save the workflow URL and artifact IDs.
   Check the source manifest against a clean detached checkout of the tested
   revision. Distinguish the PR head from any merge commit.
2. Start a fresh independent review with those inputs, the [working
   agreement](../HARNESS.md) and the [command guide](../../CONTRIBUTING.md). Use a
   clean Linux environment and new evidence directory. Run the four project
   commands at the root. Record elapsed time, outcomes and failures. Reproduce
   one control from each affected layer. Check the [witness map](../../docs/developer/verification.md),
   qualifications, archives, real stdio exchanges and removal rationale. Trace
   the effect and receipt states separately from cleanup.
3. Before reading other findings, report each finding with file and line,
   observed and expected behavior, reproduction, impact and priority. Mark
   omissions and untested clients. Inspect the Actions conclusions and download
   the artifacts for the exact revision. Pending, cancelled or failed required
   jobs leave hosted acceptance pending. Local success cannot establish it.
4. Only a reviewer with the corresponding account and client can record a live
   load or invocation. Check Codex, Claude, Gemini and Copilot separately.
   Preserve the client version, observed entry and command output, or record
   untested. Local parsing is a separate result.
5. For independent sign-off, repeat with fresh reviewers isolated from earlier
   findings. Require two consecutive clean rounds on identical frozen inputs.
   A change or required fix resets that count. Save both reports and the frozen
   manifest. Marek makes the final merge or release decision.

## Reproduce each round

Use a fresh clone with full history. Run `./tools/verify-release bootstrap`,
`./tools/verify-release test`, `./tools/verify-release package` and
`./tools/verify-release verify` in fresh shells with new external evidence
directories. Check exits and final markers. Match the complete source
manifest against Git, including missing and extra files, then check every
hash. Review failure controls, the model gate, mutation witnesses, isolated
build plans, installed API and queue records. Exercise one negative control
per affected layer. Follow the links as a reader, run examples as an external
consumer and trace success and failure for both dates through the diagrams.

Record the PR URL and head, tested merge SHA, Actions run URL, test and
verify conclusions, artifact IDs and downloaded digests. Check the tested
tree against its own SHA and explain any changes relative to the head.
Inspect fast and control logs in both artifacts and the full package, model
and runner evidence in verify. Compare with local results. Keep raw material
private. Parallel reviews in the same round count as one round. Require two
consecutive clean rounds on identical inputs before owner approval.
