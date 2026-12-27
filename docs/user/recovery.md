# When an approved call is interrupted

A host asks Triage to assign ticket `R-3` to Eva. The queue commits the
assignment, but the caller exits before it receives the reply. What can the
next process safely do? Read the stored assignment and compare it with the
original approval. Sending the assignment again would be a second decision
about a write.

## Before dispatch, save what the operator approved

Triage reads the ticket, resolves the advertised `queue.claim` declaration
under `RemoteTerms`, and checks its terms before prompting. The approval
identifies the ticket, exact title, pre-write revision, worker and stable
operation ID. Keep those five values somewhere the next process can read.
Triage emits them in its `review` event when stdout is redirected. A host
that needs crash recovery should persist the approved intent before dispatch.
The request ID on a JSON-RPC response identifies an exchange. The operation
ID in the approval identifies the assignment across processes.

On **2025-11-25** the queue can complete the write after one approval. On
**2026-07-28** this queue asks for another decision through a continuation.
The first approval already permits an immediate effect. A subsequent
decline stops the next round and preserves evidence from the first round.
If the declaration or ticket changes, review the new facts before authorizing
a new intent. [Review and dispatch](https://github.com/black-belt-badger/hekate/blob/03ec5de/triage/app/Main.hs)

## Bound the attempt

Triage calls `deadlineAfter 120000` once for the command and passes that
absolute monotonic cutoff through inspection, declaration review and
execution. Time spent deliberating consumes the remaining budget. A prompt
can still be waiting for input after the cutoff. Admission checks time again
before sending. For claims, `TRIAGE_WORKER_MS` optionally limits each
approved execution to 1–120000 milliseconds. It neither extends the
command deadline nor rolls back a remote transaction.

`supervise` gives the host a round-specific watch. Observe it to find the
outcome and the cumulative exchange history. A receipt records what Hekate
observed about a request and its release. Separately, the queue's durable
receipt records the assignment. On HTTP, Triage allows one renewed review
after a preflight lookup loses transport. It asks for consent again before
issuing work. [Supervisor policy](https://github.com/black-belt-badger/hekate/blob/03ec5de/triage/app/Supervisor.hs)
and [Hekate supervision](../../API.md#supervised-execution).

## After interruption, choose the next action from the evidence

| Observation | Safe host action |
| --- | --- |
| The first prompt was declined or reached EOF, with `NotIssued`. | End the attempt. A later write needs a fresh review and grant. Discovery traffic may already have occurred. |
| A claim reports `check-receipt` with `PossiblyIssued`, or the process died without a final event. | Reopen the same queue and perform the read below. A timeout, cancellation or missing reply leaves the effect uncertain. |
| A reply correlated, but decoding failed or the returned row disagrees with the approval. | Keep the response evidence and check the durable row against the saved approval. A matching JSON-RPC ID alone cannot settle the assignment. |
| The host already has a validated assignment result and cleanup then fails. | Keep both observations. Report the assignment and the cleanup failure separately. Repeating the claim cannot repair a transport. |

## Read the receipt from a fresh process

The [restart test](https://github.com/black-belt-badger/hekate/blob/03ec5de/triage/restart.py)
makes the opening scenario reproducible. It waits until the SQLite transaction
commits, withholds the reply, and kills the caller. From the repository's
`triage/` directory, the recovery command for its November write is the
following. Set `db` to the **same database** the interrupted caller used.

```bash
bash run.sh 2026-07-28 stdio "$db" check R-3 Eva claim-56 1 'Verify Łódź timetable'
```

Here `1` is the approved **pre-write** revision. The check requires the same
ticket, title, worker and operation ID, with stored revision exactly `2`.
The test observes one commit, one subsequent `queue.receipt` read, a
`verified` outcome and `Clean` cleanup. It also runs the dates in reverse.

With only `check R-3 Eva claim-56`, a matching identity yields
`assignment-found` and a nonzero exit. With the full approval, a missing or
mismatched receipt remains unresolved. Preserve the approval and database
for investigation. Even a verified row reports `agreement: unknown` because
the row cannot attest to the historical July agreement. Never reconstruct
the approval from the disputed reply or retry the claim to discover its result.

See the [receipt validator](https://github.com/black-belt-badger/hekate/blob/03ec5de/triage/app/Queue.hs),
[receipt cases](https://github.com/black-belt-badger/hekate/blob/03ec5de/triage/receipt.py)
and [interruption and consent cases](https://github.com/black-belt-badger/hekate/blob/03ec5de/triage/exercise.py).
