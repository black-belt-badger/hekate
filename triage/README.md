# Triage v14.14

Claim and receipt commands reject all-blank arguments before opening a peer or prompting. Embedded whitespace remains literal. July offers expire 120 seconds after creation using fractional Unix seconds. Existing integer expiry timestamps keep their original interpretation. On November HTTP initialization the version header can be omitted. An explicit header must occur once and match the supported November revision.

## Local queue consumer

[BBB #1](https://github.com/black-belt-badger/haskell-mcp/issues/1) · [Library under test](../API.md) · [Regression scenarios](FINDINGS.md)

Triage is a local work queue for assigning a reviewed ticket once. The Haskell CLI reads two pages of tools, inspects the item, asks the operator to approve a specific revision and checks the resulting receipt. An independent Python service stores the assignment in SQLite. Stop both processes and reopen the same database to find out what happened. All examples use local synthetic data.

The [HTTP relay regression](relay.py) forwards six approved assignments. Each run checks the exact stored row and then verifies it over stdio on the other protocol date. See [field parsing](../RUNTIME.md#http-field-lines) for the adapter contract.

The [response padding test](padding.py) commits one large operation over July stdio, then verifies it over November HTTP after a fresh start. The [shared field checks](../checks/http_fields.py) also cover malformed literal and valid encoded headers.

For a known queue tool, missing or extra fields, blank text, and invalid revision values yield a correlated tool result with `isError: true` and a field diagnostic. The HTTP status is 200. The advertised integer type matches the typed Haskell client. The assignment domain requires a positive revision. The peer validates arguments before reading or writing any offers or assignments. Unknown tools, malformed call envelopes and invalid continuation metadata use protocol errors. See the [November tools specification](https://modelcontextprotocol.io/specification/2025-11-25/server/tools#error-handling) and [July tools specification](https://modelcontextprotocol.io/specification/2026-07-28/server/tools#error-handling).

## Try it

Run from `experiments/replacement-v14.14/triage`. Use Linux, a UTF-8 locale, GHC 9.10.3, Cabal 3.16, Python 3.11+ with SQLite and the populated offline Cabal store used by v14. Set `CABAL_DIR` and `MCP_DEMO_STORE` if using a custom store. The client adds only the GHC `process` package to run the peer and HTTP adapter. A Java or TLA+ installation is unnecessary for this consumer.

```bash
db="$(mktemp -d)/work.db"
python3 peer.py add "$db" T-7 'Review the Łódź timetable'
python3 peer.py add "$db" T-8 'Verify platform changes'
bash run.sh 2025-11-25 stdio "$db" show T-7 T-8
bash run.sh 2026-07-28 stdio "$db" claim-pinned T-7 Ada dispatch-7
bash run.sh 2025-11-25 stdio "$db" check T-7 Ada dispatch-7 1 'Review the Łódź timetable'
```

Both `bash run.sh` and the built executable pass `+RTS`, `-RTS` and `--RTS` through as ordinary queue data. The binary uses [GHC's `-rtsopts=ignore`](https://downloads.haskell.org/ghc/9.10.3/docs/users_guide/phases.html#options-affecting-linking). The old optional `--RTS` prefix before the date still works. For example, `show A '+RTS'` requests two tickets.

Type `yes` at both July prompts. A different answer or EOF declines locally. The first approval permits a call that **can finish immediately**. This queue requests a second decision on July. November finishes in one round. To exercise a conflict, open two terminals using the same absolute database path, start `claim T-8 Ada dispatch-8` and `claim T-8 Bea dispatch-9`, and wait until both have reviewed the same revision before answering.

On July HTTP, a required protocol version, method or mirrored name must occur exactly once. Repeating a field, including under different casing, yields HTTP 400 and −32020 before routing. A rejected request leaves any pending offer available.

For loopback HTTP run `python3 peer.py http 2026-07-28 "$db"` in a terminal. It prints an ephemeral port. In a second terminal run `bash run.sh 2026-07-28 http PORT show T-7` with the printed number. Stop the service with Ctrl-C. Repeat with 2025-11-25 on both sides for initialization and pairing.

| Command | Contract |
| --- | --- |
| `show KEY [KEY]` | Read one item or request two concurrent refreshes. The caller collects results in input order. Both refreshes share one supervisor and each makes one read. |
| `claim KEY WORKER OPERATION` | Check the advertised assignment terms, then approve the displayed title, version, assignee and stable operation ID. Choose a new ID for each distinct intent. |
| `claim-pinned KEY WORKER OPERATION` | Require the July assignment-only declaration for a new write. November rejects new pinned writes. An existing row cannot attest to a historical agreement. |
| `check KEY WORKER OPERATION` | Read by identity only. A matching row returns `assignment-found` with nonzero status. A missing or mismatched receipt stays unresolved. |
| `check KEY WORKER OPERATION REVISION TITLE` | Supply the exact pre-write revision and title from the approved review. Verify all five fields, requiring the returned revision to be exactly one greater. A changed row stays unresolved. |

A two-ticket `show` still reports `inspected` with `details.rows` when both reads succeed. If either fails, the command exits nonzero and reports `unresolved` with two `details.results` entries in input order. Each entry has its `key`, `outcome` and `details`. The available row remains visible, including after November session repair. A failed operation carries its reason and available evidence. The CLI does not repeat either read.

A peer refusal now includes `details.reason`. For `Operation already used`, check the existing operation against its original approval. For `Ticket changed or already assigned`, inspect the ticket again. Neither response authorizes a retry. The [queue-specific classifier](app/Queue.hs) recognizes only five exact single-text messages. Other content becomes `Queue refused the request`. The terminal and redirected JSON present the same details with quoted text.

Save the approval before authorizing a write. Never reconstruct it from the disputed reply. Both forms of `check` are reads. A repeated `claim` or `claim-pinned` that finds the same assignment also returns `assignment-found`. Neither a full receipt verification nor an identity match establishes that an old write was pinned. The receipt reports `agreement` as `unknown`. Never resubmit the write to recover its result.

Before prompting, [the application](app/Queue.hs) compares the complete parsed `queue.claim` declaration with its own closed input and output records, tool name and exact description `Claim the reviewed ticket`. The following additions are approved individually or together.

- Absent or empty `annotations`.
- Absent or empty `_meta`, or exactly `{"org.example/assignment":{"scope":"assignment-only"}}`. A pinned call separately requires the July agreement.
- The optional `worker` input description `Name of the assignee`. When present it appears in the prompt and the JSON review event.

Unknown terms stop the operation before a prompt. The terminal refusal includes the quoted inspected title, ticket, revision, worker and operation ID. The JSON refusal shows the intended assignment and the first differing JSON Pointer after approved additions are removed. A new metadata object is reported at `/_meta`. Its contents are omitted from the refusal. JSON object order is immaterial. Array order and string values matter, so even a harmless unrecognized edit may need a policy change. The library still compares the original declaration on every attempted issue, including the approved optional values. A client cannot enforce the behavior of a remote service after observation.

A successful assignment is terminal for this queue. Unassigned rows begin at revision 1. Assignment increments the revision. Both `claim` and `check` reject an assigned row below revision 2 even if every identifier matches. The ticket row and operation ID are the receipt. The database enforces uniqueness and conditional updates in one transaction. A second attempt with the same identity sees the existing assignment. Reusing the ID for a different intent cannot silently transfer the receipt. July offers expire after 120 seconds and bind the opaque state to the exact arguments. Local identities are labels for this exercise. There is no authentication or production network service.

The command exits zero for an inspected, claimed or verified result with clean endpoint cleanup. Other outcomes exit nonzero. The final cleanup event follows the stdio child join. A nonzero child exit yields `PeerFailed` with the endpoint disposition and exit code. Keep the earlier business result and wait for process status. An absent final event means completion is unknown. When stdout is redirected, it emits JSON lines with the approval data, execution result, round-specific watch, cumulative receipts, outcome and cleanup. Prompts go to stderr. Do not sum cumulative histories across rounds. `TRIAGE_WORKER_MS` optionally limits each claim worker. The operation has a separate two-minute deadline.

## Receipt limits

Before opening SQLite, `peer.py add` checks the entire compact unassigned row, including revision 1 and empty assignee and operation fields. The 61,440-byte limit reserves room for the response envelope on both dates and bindings. An individually admissible key can still make the row too large. For example, 61,438 ASCII characters in the key leave no room for a title and the rest of the row under this policy. Some imports that previously worked on one binding are now refused on all. Existing rows are unchanged. For an oversized historical unassigned ticket, stop writers and inspect `jobs` locally in read-only mode by ticket.

Before prompting, the CLI encodes the proposed successor including the assigned worker, operation and incremented revision. The peer independently checks it before creating or consuming an offer and before assignment. The maximum row is 61,440 bytes of compact UTF-8 JSON. This leaves 4 KiB in the client’s 65,536-byte frame for the surrounding result, request ID, dated metadata and local headers. The peer reserves up to 2,048 encoded bytes for an assignment request ID. The ordinary client uses small integers. The separate request limit still applies, especially when pinned metadata repeats the operation ID.

The service preserves the complete structured row. When duplicating it inside a text block would take the result above the row budget, the text block instead directs the reader to `structuredContent`. This also makes the previously oversized v14.2 examples readable through the normal `check` command, without rewriting the store. A historical row whose structured data alone exceeds a frame still needs local inspection. Preserve the database and compare the five stored fields to the saved approval, including the exact next revision. Never infer historical pinning or repeat the claim.

The CLI reports `not-issued` before a prompt if the proposed receipt is too large, the next version is outside the portable range or the title contains a zero byte. Imported U+0000 cannot round-trip in process arguments. The peer also refuses embedded zero bytes in the assignment fields. A literal backslash followed by `u0000` is ordinary text.

### Lookup keys

A compact result alone cannot guarantee a readable assignment. Before importing a ticket or accepting a claim, the peer budgets 61,440 bytes for **each quoted lookup key** including JSON escapes. The supported Aeson encoder writes backspace and form feed as six bytes each. Python writes two, so the peer charges four additional bytes per occurrence. Tabs keep their two-byte cost. The 4 KiB allowance covers the normal CLI request envelope. The whole-row and assignment request limits still apply independently. Both keys are checked again on a follow-up, including offers saved by earlier versions. An oversized import exits before opening the store. A refused assignment leaves any existing offer untouched.

### Existing stores

An existing assignment can predate these rules. If a normal read exceeds the budget, keep the original store, stop writers and inspect it locally in read-only mode. This example reads the operation from the saved approval, including escaped characters. Use a UTF-8 JSON file with `ticket`, `title`, `expected`, `worker` and `operation` from the original review. Run it with the path to the saved approval and the local database.

```bash
python3 - approval.json work.db <<'PY'
import json, sqlite3, sys
from pathlib import Path
intent = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
db = sqlite3.connect(Path(sys.argv[2]).resolve().as_uri() + "?mode=ro", uri=True)
row = db.execute("SELECT ticket,title,version,assignee,operation FROM jobs WHERE operation=?",
                 (intent["operation"],)).fetchone()
db.close()
n = intent["expected"]
if type(n) is not int or n < 1 or row != (intent["ticket"], intent["title"], n+1,
                                         intent["worker"], intent["operation"]):
    sys.exit("Unresolved")
print("Local row matches the saved approval. Historical agreement unknown.")
PY
```

An unavailable or nonmatching record remains unresolved. Do not retry the write to obtain a receipt.

## Reproduce the exercise

```bash
out="$(mktemp -d)/run"
bash verify.sh "$out"
cat "$out/results.jsonl"
```

[verify.sh](verify.sh) builds both Cabal source archives, checks the extracted files, builds the executable against the public package and runs [the exercise](exercise.py) with isolated stores. Allow loopback access. The output includes `pkg/`, `negotiation.jsonl`, `results.jsonl` and a JSON trace per case in `traces/`. Test assertions include expected failures and the counterexamples in [the findings](FINDINGS.md). The frozen demo is never a dependency.

- [Queue](app/Queue.hs) owns typed wire products, domain checks and the optional July terms.
- [Supervisor](app/Supervisor.hs) uses the library supervisor, limits restored lookup retries to one prompt, and classifies final evidence.
- [Main](app/Main.hs) handles human decisions, overlapping reads and reconciliation.
- [Transport](app/Transport.hs) uses the package stdio adapter and a [local HTTP helper](post.py). One process sends one POST and publishes the head. It waits for the entity request, then reads bounded JSON with a six-second socket timeout. The lane owns cleanup even if it skips the read. The local queue peer returns JSON. An SSE response from another server produces a media failure in this helper. General Streamable HTTP clients must support JSON and SSE on both dates.
- [Peer](peer.py) owns the SQLite transaction and independent MCP implementation. [Instrumented scenarios](scenarios.py) can vary declarations, close a connection before or after a commit, withhold a response, or change the returned receipt. They are used only by the exercise.

The [November transport](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports#session-management) uses a session. The CLI makes one best-effort DELETE for its last live pairing on disposal. A peer can decline it. `Clean` describes local cleanup. The single-threaded queue holds at most 16 November HTTP entries, including unfinished handshakes. Valid session use refreshes recency. Initializing at capacity retires the least recently used entry, which can include a live idle client. Its next request gets 404. Recovery never replays that request. GET returns 405. A successful DELETE returns 204 without Content-Length and subsequent use returns 404, including a pending initialized notification. The readiness 404 has no JSON-RPC body. Recovery starts a new session without replaying the interrupted read. POST and DELETE strip outer spaces and tabs from each field separately, preserving duplicates for rejection. [July](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http#earlier-streamable-http-revisions) keeps no HTTP pairings and declines both legacy methods with 405.

This is an opt-in experiment with its own Cabal project. It uses no library internals, checkout example modules or demo imports. The original Triage checkout and frozen demo remain separate.
