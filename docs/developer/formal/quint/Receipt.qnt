module Receipt {
  const Fault: str
  const Mutation: str
  type S = { date: str, status: int, step: str, delivery: str, issue: str, first: str,
             owners: Set[str], repairs: int, releases: int }
  pure val Initial: Set[S] = Set("nov","jul").map(d => Set(200,404).map(h =>
    {date: d, status: h, step: "invoke", delivery: "-", issue: "-", first: "-",
     owners: Set(), repairs: 0, releases: 0})).flatten()
  val Modes = Set("ok","raised","deferred","short","clock","interrupt","field","media")
    .exclude(if (Fault == "omitMedia") Set("media") else Set())
  pure def Expired(s: S): bool = s.date == "nov" and s.status == 404
  def Body(m: str): str =
    if (m == "deferred" and Fault == "lazy") "clock"
    else if (Set("raised","deferred","field").contains(m)) "lost"
    else if (m == "short" and Fault == "asOK") "ok"
    else if (m == "media") "wrongMedia" else m
  def Read(s: S, m: str): S = {
    val invoke = s.step == "invoke"
    { ...s, delivery: m, issue: Body(m), step: if (invoke) "release" else "retire",
      first: if (invoke) (if (Fault == "firstWrong" and m == "field") "ok" else m)
        else if (Fault == "rewrite" and m == "short")
          (if (s.first == "field") "ok" else if (s.first == "ok") "field" else s.first) else s.first,
      owners: if (invoke and Expired(s)) Set("invoke")
        else if (not(invoke) and Fault == "twice" and Set("clock","interrupt").contains(m))
          s.owners.union(Set("ready")) else s.owners }
  }
  def Release(s: S): S = {
    val repair = s.step == "release" and Expired(s) and not(Set("clock","interrupt").contains(s.issue))
    val rewrite = Fault == "rewriteLast" and s.step == "retire"
    val delivered = if (s.delivery == "media") "ok" else if (s.delivery == "ok") "media" else s.delivery
    { ...s, step: if (repair) "repair" else "done",
      releases: if (Fault == "batch") (if (repair) s.releases else s.releases+1+s.repairs) else s.releases+1,
      delivery: if (rewrite) delivered else s.delivery, issue: if (rewrite) Body(delivered) else s.issue,
      status: if (Mutation == "Receipt" and s.date == "jul" and s.issue == "short")
        (if (s.status == 200) 404 else 200) else s.status }
  }
  def Next(s: S): Set[(str,S)] =
    if (Set("invoke","ready").contains(s.step)) Modes.map(m => ("Read",Read(s,m)))
    else if (Set("release","retire").contains(s.step)) Set(("Release", Release(s)))
    else if (s.step == "repair") Set(("Repair", { ...s, step: "ready", repairs: s.repairs+1 })) else Set()

  pure val RequiredModes = Set("ok","raised","deferred","short","clock","interrupt","field","media")
  pure def Provenance(s: S): bool = and {
    (s.issue == "clock") == (s.delivery == "clock"), (s.issue == "interrupt") == (s.delivery == "interrupt"),
    (s.issue == "lost") == Set("deferred","raised","field").contains(s.delivery)
  }
  pure def ExactIssue(s: S): bool = s.issue ==
    (if (Set("raised","deferred","field").contains(s.delivery)) "lost"
     else if (s.delivery == "media") "wrongMedia" else s.delivery)
  pure def ReleaseOrder(s: S): bool = s.releases ==
    (if (Set("invoke","release").contains(s.step)) 0 else if (s.step == "done") s.repairs+1 else 1)
  pure def ReadyAfterRepair(s: S): bool =
    Set("ready","retire").contains(s.step) implies (Expired(s) and s.repairs == 1)
  pure def Owner(s: S): bool = s.owners == (if (Expired(s) and s.step != "invoke") Set("invoke") else Set())
  pure def Terminal(s: S): bool = s.step == "done" implies
    (s.releases == s.repairs+1 and s.repairs ==
      (if (Expired(s) and Set("ok","raised","deferred","short","field","media").contains(s.first)) 1 else 0))
  pure def AllReads(s: S, ns: Set[S]): bool = Set("invoke","ready").contains(s.step) implies
    RequiredModes.forall(m => ns.exists(t => t.delivery == m and t.step == (if (s.step == "invoke") "release" else "retire")))
  pure def FirstRecord(s: S): bool = and {
    (s.step == "invoke") == (s.first == "-"), s.step != "invoke" implies RequiredModes.contains(s.delivery),
    Set("release","repair","ready").contains(s.step) implies s.first == s.delivery
  }
  pure def KeepFirst(s: S, t: S): bool = s.step != "invoke" implies s.first == t.first
  pure def KeepRead(s: S, t: S): bool =
    not(Set("invoke","ready").contains(s.step)) implies (s.delivery == t.delivery and s.issue == t.issue)
  pure def Advances(s: S, ns: Set[S]): bool = s.step != "done" implies ns.exists(t => s.step != t.step)
  pure def NoFieldRepair(s: S): bool = not(s.step == "done" and s.first == "field" and s.repairs == 1 and s.issue == "short")
  pure def NoRepair(s: S): bool = not(s.step == "done" and s.first == "deferred" and s.repairs == 1 and s.issue == "interrupt")
  pure def NoClock(s: S): bool = not(s.step == "done" and s.repairs == 1 and s.issue == "clock")
  pure def NoJuly(s: S): bool = not(s.step == "done" and s.date == "jul" and s.status == 404 and s.first == "deferred")
  pure def PreserveHead(s: S, t: S): bool = s.date == t.date and s.status == t.status
}
