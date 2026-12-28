module Intake {
  const Fault: str
  type S = { date: str, phase: str, generation: int, seen: str, received: int, checked: int,
             job: str, notice: str, effect: bool, checkedAt: str, otherBefore: bool }
  pure val Initial: Set[S] = Set("nov","jul").map(d => {
    date: d, phase: if (d == "nov") "starting" else "direct", generation: 1,
    seen: "-", received: 0, checked: 0, job: "absent", notice: "-", effect: false,
    checkedAt: "-", otherBefore: false })
  pure val Kinds = Set("plain","opaqueToken","badSubscription","badMeta","badReason","other")
  pure def Live(s: S): bool = Set("active","direct").contains(s.phase)
  pure def AwaitNotice(s: S): bool = Set("pending","running","committed").contains(s.job) and s.notice == "-"
  def Recognize(s: S, k: str): bool = and {
    not(Set("badMeta","badReason","other").contains(k)),
    not(Fault == "token" and k == "opaqueToken"),
    k != "badSubscription" or s.date == "nov" or Fault == "subscription"
  }
  def Next(s: S): Set[(str,S)] = Set(
    if (s.phase == "starting") Set(("Ready", { ...s, phase: "active" })) else Set(),
    if (s.date == "nov" and s.generation == 1 and s.phase == "active")
      Set(("Expire", { ...s, phase: "cold", generation: 2 })) else Set(),
    if (s.phase == "cold") Set(("Reopen", { ...s, phase: "starting" })) else Set(),
    if (s.job == "absent") Set(("Receive", { ...s, seen: s.phase, received: s.generation,
      job: if (Live(s) or Fault == "late") "pending" else "rejected" })) else Set(),
    if (s.job == "pending") Set(("Validate", { ...s, checked: s.generation, checkedAt: s.phase,
      job: if (Live(s) and (s.received == s.generation or Fault == "rebind")) "running" else "rejected" })) else Set(),
    if (s.job == "running" and not(s.effect)) Set(("Apply", { ...s, effect: true })) else Set(),
    if (s.job == "running" and s.effect and not(Fault == "strand" and s.notice == "other")
        and not(Fault == "noJuly" and s.date == "jul"))
      Set(("Commit", { ...s, job: "committed" })) else Set(),
    if (AwaitNotice(s)) Kinds.filter(k => not(Fault == "omit" and k == "opaqueToken")).map(k =>
      ("Cancel", { ...s, notice: k, otherBefore: k == "other" and s.job != "committed",
        job: if (Recognize(s,k) and (s.job != "committed" or Fault == "undo")) "suppressed" else s.job }))
    else Set()
  ).flatten()
  pure def Ordered(s: S): bool = s.effect implies (s.date == "jul" or s.seen == "active")
  pure def SamePair(s: S): bool = Set("running","committed").contains(s.job) implies s.checked == s.received
  pure def CurrentWork(s: S, ns: Set[S]): bool =
    (s.job == "pending" and s.received == s.generation and Live(s)) implies ns.exists(t => t.job == "running")
  pure def AcceptLive(s: S, ns: Set[S]): bool =
    (s.job == "absent" and (s.date == "jul" or s.phase == "active")) implies ns.exists(t => t.job == "pending")
  pure def NoticeEnabled(s: S, ns: Set[S]): bool = AwaitNotice(s) implies
    Set("plain","opaqueToken","badSubscription","badMeta","badReason","other").forall(k => ns.exists(t => t.notice == k))
  pure def Cancellation(s: S, t: S): bool = {
    val stops = if (s.date == "nov") Set("plain","opaqueToken","badSubscription") else Set("plain","opaqueToken")
    (s.notice == "-" and t.notice != "-" and s.job != "committed") implies
      t.job == (if (stops.contains(t.notice)) "suppressed" else s.job)
  }
  pure def Final(s: S, t: S): bool =
    Set("committed","suppressed","rejected").contains(s.job) implies (t.job == s.job and t.effect == s.effect)
  pure def CanFinish(s: S, ns: Set[S]): bool = s.job == "running" implies
    (if (s.effect) ns.exists(t => t.job == "committed") else ns.exists(t => t.effect and t.job == "running"))
  pure def StaleDenied(s: S, ns: Set[S]): bool =
    (s.job == "pending" and s.received != s.generation) implies ns.exists(t => t.job == "rejected")
  pure def ColdDenied(s: S, ns: Set[S]): bool =
    (s.job == "absent" and Set("cold","starting").contains(s.phase)) implies ns.exists(t => t.job == "rejected")
  pure def FreshOnly(s: S, t: S): bool = (s.job != "running" and t.job == "running") implies
    (s.job == "pending" and s.received == s.generation and Live(s))
  pure def EffectRequiresWorker(s: S, t: S): bool = (not(s.effect) and t.effect) implies
    (s.job == "running" and t.job == "running" and s.checked == s.received)
  pure def CommitRequiresWork(s: S, t: S): bool = (s.job != "committed" and t.job == "committed") implies
    (s.job == "running" and s.effect and t.effect)
  pure def NoEarlyRefusal(s: S): bool = not(s.seen == "starting" and s.checked == 0 and s.phase == "active"
    and s.generation == 1 and s.job == "rejected")
  pure def NoReplacement(s: S): bool = not(s.seen == "active" and s.received == 1 and s.checked == 2
    and s.checkedAt == "active" and s.job == "rejected")
  pure def NoLateCancel(s: S): bool = not(s.date == "jul" and s.notice == "opaqueToken" and s.effect and s.job == "suppressed")
  pure def NoSuccess(s: S): bool = not(s.date == "nov" and s.job == "committed" and s.notice == "other" and s.otherBefore)
  pure def NoJulyCommit(s: S): bool = not(s.date == "jul" and s.job == "committed" and s.otherBefore)
}
