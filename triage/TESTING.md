# Triage regression scenarios

The [admission runner](admission.py) checks 154 wire cases on both dates and bindings. Invalid tool input returns a correlated refusal with its diagnostic. On July it also checks the completed result metadata and the stored offer before a corrected continuation. Protocol errors retain their own controls.

The 137 workflows run the [Triage caller](app/Main.hs) against an [instrumented peer](scenarios.py) on both protocol dates. Separate checks cover receipts, child processes, recovery and wire behavior. Both packages build from source distributions.

| Scenarios | Required evidence |
| --- | --- |
| `initial-field`, `initial-output`, `initial-title`, `initial-meta`, `initial-annotation` | Repeat the same unexpected declaration on both scans. Decline before the first prompt even with scripted approval. Check the differing path and the intended ticket, title, version, assignee and operation. No claim call, assignment or summary. |
| `approved-field`, `approved-annotation` | Allow the [approved variants](README.md). Show the accepted field description on each review. Require one committed assignment. |
| `assigned-one` | Return a matching assignment at revision 1 on both read paths. Require two unresolved domain failures, no prompts, no write calls and an unchanged store. |
| `restore-drift` | Lose the July HTTP continuation lookup, prompt again and change metadata on the restored scan. Expect `OfferChanged`, one initial call and no follow-up or write. |
| `different-initial`, `wrong-policy` | The declaration must be available before any write prompt. Triage checks the exact description and, when advertised, the private assignment scope. Reject unexpected terms locally even with scripted approval. No claim, assignment or summary entry. |
| `after-review`, `metadata`, `field`, `whitespace` | Change only the selected declaration after initial approval. Expect `OfferChanged`, no business receipt and no write. The raw comparison includes data omitted by the compact offer. |
| `duplicate`, `disappear`, `reorder` | Reject ambiguous or missing entries. Reordering object members must still allow the claim. |
| `drift`, `changed-pinned`, `pinned` | Recheck the July follow-up and required agreement. Refuse an unavailable agreement before asking. November retains its rejection of the private agreement. |
| `before`, `loss`, `interrupt` | Disconnect on opposite sides of commit or interrupt the worker after commit. Preserve uncertainty. Reopen SQLite through a new process. Verify an existing matching row, leave a missing one unresolved and never retry a claim during recovery. |
| `wrong`, `malformed`, `reuse-operation` | Validate domain identity and typed shape separately. No conflicting receipt can confirm a different claim. |
| `overlap`, `race`, `stale` | The shared supervisor admits each read once. Competing connections still need a service transaction. One same-version writer wins. A subsequent edit invalidates both stale intents. |
| `lookup-loss`, `stop-retry` | A restored HTTP lookup offers another decision in round one, giving review sequence 0, 1, 1. The operator can deny it. Terminate after loss of the stdio peer. |
| `natural-version`, `additional-fields` | Fail before prompting. Report the missing maximum at input `properties.expected.maximum` and the extra output property at `properties.team` with expected and received values. |
| `normal`, `decline`, `eof`, `stop-followup`, `expire` | Preserve lifecycle and pagination. Check cross-date reads, initial and follow-up refusals, empty input, and November HTTP re-initialization without business replay. |

The expected count is 31 November stdio, 32 November HTTP, 36 July stdio and 38 July HTTP cases. In a normal inspect-and-claim sequence with two pages the peer observes ten November messages or fourteen July messages. The count includes the preparation scan. The extra July prompt comes from the queue's state-only input requirement.

## Operator diagnostics

[Operator diagnostics](diagnostics.py) exercises missing keys in both positions, a reused operation, a ticket edited after inspection and an unknown multi-line refusal. Run all five on both dates and bindings, once with redirected stdout and once through a pseudo-terminal. The 20 comparisons cover 40 CLI invocations. Require identical details, a nonzero exit, no replay, no extra claim and no assignment by the client. Verify the complete row, including a quoted multi-line title. Unknown peer content must stay out of the report.

[Expiry](expiry.py) checks the failed key and the successful sibling for both dates. [Readiness retirement](retirement.py) checks the same ordered output after a single November repair and both reasons when neither read reaches the queue. It verifies that no second repair or automatic read occurs.

## Session retirement

[Retirement](retirement.py) exercises the actual queue and CLI. Fifteen competing handshakes leave the first pairing live. Sixteen evict it. Explicit deletion has the same effect on readiness. A valid expired notification gives an empty 404. One repair lets the sibling read run, while the combined command remains unresolved. A relay that changes only the 404 to 400 restores the original two failures. Padding on either DELETE field must preserve successful retirement, duplicate fields must leave the session live and 204 must omit Content-Length. [Lifetime](lifetime.py) uses fresh request IDs for repeated November lists.

## Paired reads and worker lifetime

[PairScope](PairScope.hs) drives the real supervisor and ticket reader through interrupted joins and a synchronous sibling failure. [Expiry](expiry.py) checks status preservation and independent paired reads through the packaged CLI. [Lifetime](lifetime.py) measures peer counts separately from local disposal, including abandoned initialization and eviction. [The runner](verify.sh) checks 12, 13 and 27 records respectively.

## HTTP response padding

[Padding](padding.py) checks six response variants including 4,352 spaces and tabs. The request size must remain 61,185 bytes with the same sequence of calls and no changes to the store. [July fields](https://github.com/black-belt-badger/hekate/blob/fd7efce79a3c3db0b29279ac88f238bd322808af/checks/http_fields.py) sends 23 Triage requests covering method, tool, prompt and URI with exact correlation. The legitimate encoded controls still reach ordinary routing.

## Header fields and forwarded claims

- The [field-line checks](https://github.com/black-belt-badger/hekate/blob/fd7efce79a3c3db0b29279ac88f238bd322808af/checks/fields.py) send 32 requests to Triage. Require 30 exact reads, including padded November session IDs. Names with an extra space or tab inside the encoded value remain mismatches. Keep all 50 repeated-field checks.
- The [relay](relay.py) varies only the final request. Test the original format, a trailing space and a trailing tab on each date. Require identical approvals, one committed version change, no remaining offer and a verified receipt on the opposite date. Recovery leaves the database unchanged.

## Repeated headers and terminal refusals

- [Repeated fields](repeated.py) checks all three required July headers on read, offer, assignment, prompt and resource requests. Every refusal preserves the stored row and all outstanding offers. An ordinary follow-up then spends the offer once.
- [Terminal refusals](refusals.py) changes only the title on each disallowed declaration, including a quoted name and embedded newline. Check the first terminal line and structured refusal, reject any prompt and observe only reads.

## Argument and storage bounds

- [Argument and import tests](limits.py) pass literal runtime delimiters as ticket keys, titles, worker names and operations. Verify ordered paired reads, exact approvals, unresolved mismatches and byte-identical stores after reads. Check both new and existing stores on import refusal.
- [Service tests](https://github.com/black-belt-badger/hekate/blob/fd7efce79a3c3db0b29279ac88f238bd322808af/checks/edges.py) require a blocked call before valid November readiness and check the July mirrored header before method routing.
- [Joint boundary tests](lookup.py) combine both charged lookups and the compact assigned row at the limit. Compare one byte more in the title and four bytes more in the lookup charge.

## Mixed writers and metadata

[Mixed writers](lookup.py) use compact JSON against an unmodified peer and the installed client for recovery. Compare both keys just below or at the allowance with rejected keys above it. Exercise 12,000-character backspace and form-feed cases, tabs with identical compact lengths, short escaped keys, long ASCII, quotes, four-byte characters and U+2028. Inspect SQLite after each refusal, including offers created under the previous policy.

[Metadata tests](https://github.com/black-belt-badger/hekate/blob/fd7efce79a3c3db0b29279ac88f238bd322808af/checks/metadata.py) run against both services. Exercise missing and malformed objects, progress token variants, opaque extensions and July logging levels. The [July request schema](https://modelcontextprotocol.io/specification/2026-07-28/schema#requestmetaobject) and [November token schema](https://modelcontextprotocol.io/specification/2025-11-25/schema#progresstoken) define the sender types. The rejection policy and exact errors are implementation choices.

## Request admission and recovery

[Direct requests](admission.py) cover 31 November cases and 32 July cases per binding. Both [November](https://modelcontextprotocol.io/specification/2025-11-25/basic#requests) and [July](https://modelcontextprotocol.io/specification/2026-07-28/basic#requests) require a string or integer ID. Check it before any session or business action. Keep zero and the empty string legal. The service uses signed 64-bit integer IDs. Mixed result and error fields in requests fail the same local envelope policy as the Haskell service.

The queue has no [November task support](https://modelcontextprotocol.io/specification/2025-11-25/basic/utilities/tasks#tool-level-negotiation). Reject task augmentation with −32601. Check the recognized [July capability objects](https://modelcontextprotocol.io/specification/2026-07-28/schema#clientcapabilities). Locally reject supplied `inputResponses` with −32602 because this service offers state-only continuations. [JSON Schema integers](https://json-schema.org/understanding-json-schema/reference/numeric#integer) include `1.0` and `10e-1`. Parse decimals exactly before converting bounded integral values. Cases include a fractional near-miss and the last usable successor.

[Recovery cases](roundtrip.py) compare the actual durable row with the saved intent after normal claims and after losing a committed reply. Read by full approval, identity and ticket on the original and opposite profiles and bindings. Test one byte beyond the limit, an escaped multibyte title at the limit, a revision changing from 9 to 10 and an imported zero byte. See [receipt limits](README.md#receipt-limits).

## Receipts and interrupted writes

- [24 receipt cases](receipt.py) compare the actual approved title and next revision after process restart. A controlled service repeats the same altered response on every path. Require a single stored assignment and count every business invocation.
- [42 controls](probe.py) cover pinned and ordinary writes, overlapping claims, early refusal, late drift and clean versus failed child joins. [Two forced terminations](restart.py) recover on the opposite date without a second write.
- [38 wire observations](wire.py) require silent notification handling over pipes and empty 202 over HTTP, a correlated invalid cursor error followed by a good listing, [November ping](https://modelcontextprotocol.io/specification/2025-11-25/basic/utilities/ping), July method removal, object-valued [extension settings](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning) and decoded [July name comparisons](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http#server-validation). The pagination recommendation is tested on [November](https://modelcontextprotocol.io/specification/2025-11-25/server/utilities/pagination) and [July](https://modelcontextprotocol.io/specification/2026-07-28/server/utilities/pagination).

## Dated negotiation

[33 additional requests](negotiation.py) run against child processes over pipes and loopback HTTP. They check IDs, success and error envelopes, status and exposed pairing headers. The harness also inspects a local peer’s session map after invalid initialization.

- The [November schema](https://modelcontextprotocol.io/specification/2025-11-25/schema#initializerequestparams) requires version, client identity and capabilities before pairing. The queue checks their types and the identity’s name and version.
- [July metadata](https://modelcontextprotocol.io/specification/2026-07-28/basic) requires version and capabilities. An omitted identity is valid. An invalid supplied identity is rejected. A matching unsupported version produces `-32022` with requested and supported values under [version negotiation](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning). [Streamable HTTP](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http) carries that failure as 400. A conflicting version header produces `-32020`.

The simple peer supports these local tool workflows. It uses no real accounts and does not model a remote peer changing its behavior without changing its declaration. Liveness, authenticated users, arbitrary schemas, streaming HTTP and production durability remain outside the experiment.
