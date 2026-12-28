// Reviewed specializes the Interaction machine. Its seven extra fields
// are fixed and projected away in the low-level instance.
module Interaction {
  const MaxRound: int
  const MaxRetry: int
  const Slots: int
  const Fault: str
  const Reviewed: bool
  const Mutation: str
  type S = {
    phase: str, owner: str, sealed: bool, current: bool, round: int, retry: int,
    jobs: List[str], worker: str, claimed: bool, issued: Set[int], result: str,
    cleanup: str, events: Set[str], remote: str, bound: str, seen: str,
    outcome: str, settled: str, bad: Set[str], receipt: str
  }
  type Edges = Set[(str, S)]
  pure val Catalogue = Set("A", "B", "invalid")
  val Initial: Set[S] = (if (Reviewed) Catalogue else Set("A")).map(x => {
    phase: "Review", owner: "active", sealed: false, current: true, round: 0,
    retry: 0, jobs: range(0, Slots).foldl([], (a, i) => a.append("empty")),
    worker: "idle", claimed: false, issued: Set(), result: "None", cleanup: "Pending",
    events: Set(), remote: x, bound: "-", seen: "-", outcome: "unissued",
    settled: "open", bad: Set(), receipt: "unread"
  })
  pure def Idle(s: S): bool = Set("idle", "joined").contains(s.worker)
  pure def Terminal(s: S): bool = Set("Stopped", "Finished").contains(s.phase)
  pure def note(xs: Set[str], when: bool, x: str): Set[str] =
    if (when) xs.union(Set(x)) else xs

  def SlotsAt(s: S, w: int): Edges = {
    val live = not(s.sealed) and s.phase == "Review" and Idle(s)
    val j = s.jobs[w]
    val cleared = s.jobs.replaceAt(w, "empty")
    Set(
      if (live and j == "empty" and (not(Reviewed) or s.bound != "-" or Fault == "blind"))
        Set(("Grant", { ...s, jobs: s.jobs.replaceAt(w, "now") })) else Set(),
      if (live and (j == "now" or (Fault == "old" and j == "old")))
        Set(("Start", { ...s, jobs: cleared, events: note(s.events, j != "now", "stale"),
          phase: "Resolving", worker: "running", claimed: true })) else Set(),
      if (j != "empty") Set(("Discard", { ...s, jobs: cleared })) else Set()
    ).flatten()
  }
  def Other(s: S): Edges = {
    val observed = if (Mutation != "Reviewed") s.remote else if (s.remote == "A") "B"
                   else if (s.remote == "B") "A" else s.remote
    Set(
      s.jobs.indices().map(w => SlotsAt(s, w)).flatten(),
      if (s.current) Set(("Rotate", { ...s, current: false })) else Set(),
      if (s.owner == "active") Set(("Leave", { ...s, owner: "leaving" })) else Set(),
      if (s.phase == "Review" and not(s.sealed) and Idle(s))
        Set(("Refuse", { ...s, phase: "Stopped" })) else Set(),
      if (Reviewed and (Fault != "freezeIssued" or s.phase != "Issued"))
        Catalogue.exclude(Set(s.remote)).map(x => ("Change", { ...s, remote: x })) else Set(),
      if (Reviewed and s.bound == "-" and not(s.sealed) and s.phase == "Review" and s.current
          and (s.remote != "invalid" or Fault == "schema"))
        Set(("Inspect", { ...s, bound: observed })) else Set()
    ).flatten()
  }

  def Issue(s: S): Edges = {
    val allowed = not(Reviewed) or (s.seen != "-" and (s.seen == s.bound or Fault == "drift"))
    if (s.phase == "Resolving" and Fault != "noIssue" and (not(s.sealed) or Fault == "late")
        and (s.current or Fault == "rotation") and allowed)
      Set(("Issue", { ...s, phase: "Issued", issued: s.issued.union(Set(s.round)),
        events: s.events.note(s.sealed or s.owner == "gone", "closed")
          .note(not(s.current), "changed").note(s.issued.contains(s.round), "duplicate"),
        bad: note(s.bad, Reviewed and s.seen != s.bound, "drift"),
        outcome: if (Reviewed) "unknown" else s.outcome }))
    else Set()
  }
  def Promote(s: S): Edges =
    if (s.phase == "Retiring" and (not(s.sealed) or Fault == "lateHandoff")
        and (s.current or Fault == "rotatedHandoff"))
      Set(("Promote", { ...s, phase: "Review", round: s.round+1, retry: 0, worker: "returning",
        jobs: if (Fault == "omitPast") s.jobs else
          s.jobs.foldl([], (a, j) => a.append(if (j == "empty") j else "past")),
        seen: if (Reviewed and Fault != "keepHandoff") "-" else s.seen,
        events: s.events.note(s.sealed, "lateOffer").note(not(s.current), "rotatedOffer") }))
    else Set()
  def Claims(s: S): Edges =
    if (s.worker != "returning") Set() else {
      val restore = s.phase == "Restored"
      val released = { ...s, worker: "released", claimed: false,
        phase: if (restore) (if (s.sealed) "Stopped" else "Review") else s.phase,
        retry: if (restore) s.retry+1 else s.retry,
        jobs: if (restore and Fault != "omitAge")
          s.jobs.foldl([], (a, j) => a.append(if (j == "now") "old" else j)) else s.jobs }
      Set(("ReleaseClaim", released)).union(
        if (Fault != "settle") Set(("InterruptReturn", released))
        else if (restore) Set(("InterruptReturn", { ...s, worker: "joined" })) else Set())
    }
  def Return(s: S): Edges =
    if (s.settled == "open" and s.owner == "gone" and (Idle(s) or Fault == "early"))
      Set(("Return", { ...s, settled:
        if (s.outcome == "accepted") "confirmed"
        else if (not(Set("lostBefore", "lostAfter").contains(s.outcome))) "stopped"
        else if (Fault == "assume") "confirmed"
        else if (Fault == "guess" and s.outcome == "lostAfter") "verified"
        else if (Fault == "silent" and s.round > 0) "stopped" else "uncertain" }))
    else Set()
  def Check(s: S): Edges = {
    val reads = if (s.outcome == "lostAfter") Set("identity", "conflict", "matched") else Set("absent")
    if (s.settled == "uncertain")
      reads.map(r => ("Check", { ...s, receipt: r, settled:
        if (Fault == "wrongReceipt" and r == "absent") "verified"
        else if (Fault == "missingFirst" and s.round == 0 and r == "absent") "stopped"
        else if (r == "matched" or (Fault == "weak" and r == "identity")) "verified"
        else "unresolved" }))
    else Set()
  }

  // The entire disjunction is one action for weak fairness. Neither
  // Check nor the environment (including catalogue churn) belongs to it.
  def Advance(s: S): Edges = Set(
    if (s.owner == "leaving") Set(
      ("Seal", { ...s, owner: "sweeping", sealed: true }),
      ("InterruptExit", { ...s, owner: if (Fault == "seal") "gone" else "sweeping", sealed: Fault != "seal" })
    ) else Set(),
    if (s.owner == "sweeping") Set(("Exit", { ...s, owner: "gone",
      phase: if (s.phase == "Review") "Stopped" else s.phase })) else Set(),
    if (s.phase == "Resolving" and s.worker == "running")
      Set(("Preflight", { ...s, phase: if (s.retry < MaxRetry) "Restored" else "Stopped",
        worker: "returning", seen: if (Reviewed and Fault != "keepRetry") "-" else s.seen })) else Set(),
    if (Reviewed and s.phase == "Resolving" and s.seen == "-")
      Set(("Sample", { ...s, seen: if (Fault == "cached" and s.round > 0 and s.retry > 0)
        s.bound else s.remote })) else Set(),
    Issue(s),
    if (Reviewed and s.phase == "Issued")
      Set("lostBefore", "lostAfter").map(x => ("Lose", { ...s, phase: "Stopped", worker: "returning", outcome: x }))
    else if (Set("Resolving", "Issued", "Retiring").contains(s.phase))
      Set(("Stop", { ...s, phase: "Stopped", worker: "returning" })) else Set(),
    if (s.phase == "Issued" and s.round < MaxRound)
      Set(("Ask", { ...s, phase: "Retiring", outcome: if (Reviewed) "intermediate" else s.outcome })) else Set(),
    Promote(s),
    if (s.phase == "Issued")
      Set(("Publish", { ...s, phase: "Published", result: "Answer", events: note(s.events, s.sealed, "drained"),
        outcome: if (Reviewed) "accepted" else s.outcome })) else Set(),
    if (s.phase == "Published")
      Set("Released", "Interrupted").map(x => ("Release", { ...s, phase: "Finished", worker: "returning",
        cleanup: x, result: if (Fault == "drop" and x == "Interrupted") "None" else s.result })) else Set(),
    Claims(s),
    if (s.worker == "released") Set(("Join", { ...s, worker: "joined" })) else Set(),
    if (Reviewed) Return(s) else Set()
  ).flatten()
  def AdvanceR(s: S): Edges = Advance(s).map(e => ("AdvanceR", e._2))
  def Next(s: S): Edges =
    if (Reviewed) AdvanceR(s).union(Check(s)).union(Other(s).map(e => ("NextR", e._2)))
    else Advance(s).union(Other(s))

  var machine: S
  action advance = {
    nondet edge = (if (Reviewed) AdvanceR(machine) else Advance(machine)).oneOf()
    machine' = edge._2
  }
  temporal Fair = advance.weakFair(machine)
  temporal Claimed = machine.claimed leadsTo not(machine.claimed)
  temporal Sealed = machine.sealed leadsTo Terminal(machine)
  temporal Leaving = (machine.owner == "leaving") leadsTo (machine.owner == "gone")
  temporal Returning = (machine.worker == "returning") leadsTo Idle(machine)
  temporal Progress = and { Claimed, Sealed, Leaving, Returning }
  temporal FinishR = (machine.owner == "gone") leadsTo (machine.settled != "open")

  pure def NoStale(s: S): bool = not(s.events.contains("stale"))
  pure def NoLate(s: S): bool = not(s.events.contains("closed"))
  pure def Pinned(s: S): bool = not(s.events.contains("changed"))
  pure def UniqueIssue(s: S): bool = not(s.events.contains("duplicate")) and s.issued.size() <= s.round+1
  pure def Preserved(s: S): bool = Set("Published","Finished").contains(s.phase) implies s.result == "Answer"
  pure def ExitSealed(s: S): bool = s.owner == "gone" implies s.sealed
  pure def JoinedIdle(s: S): bool = s.worker == "joined" implies (not(s.claimed) and s.phase != "Restored")
  pure def HandoffOpen(s: S): bool = not(s.events.contains("lateOffer"))
  pure def HandoffPinned(s: S): bool = not(s.events.contains("rotatedOffer"))
  pure def Coherent(s: S): bool = and {
    s.claimed == Set("running","returning").contains(s.worker),
    s.phase == "Review" implies not(s.issued.contains(s.round)),
    Set("Issued","Retiring","Published","Finished").contains(s.phase) implies s.issued.contains(s.round),
    s.cleanup != "Pending" implies s.phase == "Finished"
  }
  pure def Renewed(s: S): bool =
    (s.phase == "Review" and s.worker == "released" and s.retry > 0) implies
      s.jobs.indices().forall(w => s.jobs[w] != "now")
  pure def Advanced(s: S): bool =
    (s.phase == "Review" and Set("returning","released").contains(s.worker) and s.round > 0 and s.retry == 0)
      implies s.jobs.indices().forall(w => Set("empty","past").contains(s.jobs[w]))
  def NoSuccess(s: S): bool = not(s.phase == "Finished" and s.round == MaxRound and s.retry > 0 and
    s.cleanup == "Interrupted" and s.worker == "joined" and s.owner == "gone")
  pure def NoRecovery(s: S): bool = not(s.phase == "Review" and s.retry > 0 and not(s.sealed) and s.worker == "joined")
  pure def NoDrain(s: S): bool = not(s.phase == "Finished" and s.events.contains("drained") and
    s.worker == "joined" and s.cleanup == "Released")

  // Reviewed safety and history
  pure def Known(s: S): bool = s.bound == "-" implies
    (s.jobs.indices().forall(w => s.jobs[w] == "empty") and s.issued == Set())
  pure def Compatible(s: S): bool = s.bound != "invalid"
  pure def BoundAtIssue(s: S): bool = not(s.bad.contains("drift"))
  pure def Cleared(s: S): bool = s.phase == "Review" implies s.seen == "-"
  pure def BindingStays(s: S, t: S): bool = s.bound != "-" implies t.bound == s.bound
  pure def LostStays(s: S): bool = Set("uncertain","verified","unresolved").contains(s.settled)
    implies Set("lostBefore","lostAfter").contains(s.outcome)
  pure def ReturnedAnswer(s: S): bool =
    (s.settled != "open" and s.outcome == "accepted") implies s.settled == "confirmed"
  pure def JoinedOnReturn(s: S): bool = s.settled != "open" implies (Idle(s) and not(s.claimed) and s.sealed and Terminal(s))
  pure def NoGuess(s: S): bool = s.settled == "confirmed" implies s.outcome == "accepted"
  pure def Verified(s: S): bool = s.settled == "verified" implies s.outcome == "lostAfter"
  pure def OutcomeStable(s: S): bool = s.outcome == "accepted" implies s.result == "Answer"
  pure def NoVerified(s: S): bool = s.settled != "verified"
  pure def NoMissing(s: S): bool = s.settled != "unresolved"
  pure def Changed(s: S): bool = s.seen != "-" and s.seen != s.bound
  pure def NoChangedSample(s: S): bool = not(Changed(s) and s.phase == "Stopped" and s.issued == Set())
  pure def NoRetryChange(s: S): bool = not(s.phase == "Resolving" and s.retry > 0 and Changed(s))
  pure def NoHandoffChange(s: S): bool = not(s.phase == "Resolving" and s.round > 0 and s.retry == 0 and Changed(s))
  pure def ChangeDuringIssue(s: S, t: S): bool =
    s.phase == "Issued" and t.remote != s.remote and t == { ...s, remote: t.remote }
  pure def CanChangeIssued(s: S, nexts: Set[S]): bool =
    s.phase == "Issued" implies nexts.exists(t => ChangeDuringIssue(s, t))
  pure def NoLateChange(s: S, t: S): bool = not(s.remote == s.bound and s.seen == s.bound and ChangeDuringIssue(s,t))
  pure def NoFollow(s: S): bool = not(s.round > 0 and s.retry > 0 and s.settled == "confirmed")
  pure def NewSample(s: S, t: S): bool = (s.seen == "-" and t.seen != "-") implies
    (s.phase == "Resolving" and t.phase == "Resolving" and t.seen == s.remote and t.remote == s.remote)
  pure def ReturnKnowledge(s: S, t: S): bool =
    (s.settled == "open" and t.settled != "open" and Set("lostBefore","lostAfter").contains(s.outcome))
      implies t.settled == "uncertain"
  pure def LookupBeforeVerification(s: S, t: S): bool = (s.settled != "verified" and t.settled == "verified") implies
    (s.settled == "uncertain" and s.receipt == "unread" and t.receipt == "matched" and s.outcome == "lostAfter")
  pure def ReceiptResult(s: S): bool = (s.receipt == "matched" implies s.settled == "verified") and
    (Set("conflict","identity").contains(s.receipt) implies s.settled == "unresolved")
  pure def MissingIsUnresolved(s: S): bool = s.receipt == "absent" implies s.settled == "unresolved"
  pure def NoMissingFirst(s: S): bool = not(s.round == 0 and s.receipt == "absent" and s.settled == "unresolved")
  pure def NoRestoredChange(s: S): bool = not(s.phase == "Resolving" and s.round > 0 and s.retry > 0 and Changed(s))
  pure def NoLostBeforeFollow(s: S): bool = not(s.round > 0 and s.settled == "unresolved" and s.receipt == "absent")
  pure def NoLostAfterFollow(s: S): bool = not(s.round > 0 and s.settled == "verified" and s.receipt == "matched")
  pure def NoConflict(s: S): bool = s.receipt != "conflict"
  pure def NoIdentity(s: S): bool = s.receipt != "identity"
  pure def SelectedAtInspect(s: S, t: S): bool = (s.bound == "-" and t.bound != "-") implies
    (t.bound == s.remote and t.remote == s.remote)
}
