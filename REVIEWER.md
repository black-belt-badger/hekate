# Independent review

1. Freeze the issue text and acceptance criteria, PR head, target base, tested
   merge SHA if different, `import-v14.14^{commit}`, diff, lock, tool versions,
   worker counts and evidence digests. Save the workflow URL and artifact IDs.
   Check the source manifest against a clean detached checkout of the tested
   revision. Distinguish the PR head from any merge commit.
2. Start a fresh independent review with those inputs, the [working
   agreement](AGREEMENT.md) and the [command guide](CONTRIBUTING.md). Use a
   clean Linux environment and new evidence directory. Run the four project
   commands at the root. Record elapsed time, outcomes and failures. Reproduce
   one control from each affected layer. Check the [witness map](VERIFICATION.md),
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
