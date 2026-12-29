# Python dependency inventory

The policy at the repository root records exact staged caller keys, counts
and archive labels. The [caller map](callers.tsv) identifies the inputs,
check or output, caller and migration issue for each of the 100 baseline
scripts. Issue numbers in its final column refer to Hekate. The owner of a
replacement test must preserve its good case and its distinguishing failure.

| Path through Hekate | Where Python is required today |
|---|---|
| Before mode dispatch | Every supported release command resolves paths and the evidence directory via paths.py. Each bounded stage uses deadline.py. |
| Bootstrap (all modes) | bootstrap.sh checks interpreter modules and sockets, provisions the pinned formal toolchain and reads Cabal configuration. Metadata runs graphs.py on actual Stack and Cabal plans. |
| Test and verify | Guidance, workflow, progress, path and navigation checks, plus failure controls. Counting source files alone misses inline commands in shell scripts. |
| Package and verify | Inspect real Cabal archives and dependencies, check the installed API and run the guides. Package declarations and examples in Markdown have distinct inventory categories. |
| Full verify | Run the Quint collector, integration checkers, installed consumers and mutation trials. The 17 runner records and their expected detectors remain the migration reference. |
| Installed examples | The three calls in Triage Transport.hs launch its shipped peer and HTTP helper. Red's packaged driver is a user-facing example. These are migration work. |
| Independent interoperability | The wire peer in test/integration/wire/peer.py exchanges independently encoded MCP frames with the Haskell implementation. Its source and its source-suite launch have individual Peer records. The remaining orchestration and fixtures are migration work, including Triage fixtures derived from its shipped implementation. |
| Historical and uncalled files | No tracked script was identified as historical-only at this revision. graphs.py and the Red example both have real consumers. |

The initial tree at b45c749 had 100 Python source files, 97 distinct mandatory
keys (101 occurrences before peer classification), and three installed
Haskell launches. Each builder ships zero Python files in client and shared,
one in server and two in Triage. Compare counts per artifact rather than
summing copies from Stack, Cabal and Git. Static counts describe paths to
inspect; they cannot establish which process ran in a particular invocation.
The new guard job runs independently on pull requests and pushes to main
alongside both existing Linux release modes. Its JSONL artifact records what
was checked. The pre-adoption [Linux run](https://github.com/black-belt-badger/hekate/actions/runs/52558016223)
took 12m40s for test and 29m41s for verify, each with its own evidence artifact.

## Running the guard

Build the immutable haskell-verification-tools revision in the
[workflow](../../.github/workflows/python-guard.yml) using its own locked
Stack project. Stage the intended source and policy, then run from the root:

```bash
tools/python-guard/check /absolute/path/to/python-guard "$base_sha" > /tmp/hekate-inventory.jsonl
tools/python-guard/controls /absolute/path/to/python-guard
```

Use the PR target commit or the main push's previous commit. The first
adoption validates a fixed reviewed policy blob against fresh inputs because
the original main commit has no policy. All later comparisons require the
base commit's policy. The job creates each sdist in an empty builder-specific
directory, including zero-hit archives. The upstream tool reads the Git index
and the actual archive members. An addition, unreviewed exception, stale
allowance or missing archive must fail. To retire a caller, stage the source
change and lower its exact count (or remove the exhausted row) in the same
change. Preserve the metadata of remaining exceptions. Review the file, the
pinned tool and workflow changes together; never regenerate policy in CI.
