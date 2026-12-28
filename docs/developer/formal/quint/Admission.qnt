// The scheduler is fixed at InitR with remote A. Only outcome, settled
// and receipt vary among the inherited fields.
module Admission {
  const Fault: str
  const Mutation: str
  type Key = (int, int)
  type S = { profile: str, ticketKey: Key, opKey: Key, stage: str, attempt: str,
             denied: Set[str], outcome: str, settled: str, receipt: str }
  type Edges = Set[(str, S)]
  pure val Keys = Set((5,0), (24003,0), (24003,12000), (20484,10239), (20485,10239),
    (61440,0), (61441,0), (30679,0), (30680,0), (30681,0), (30680,7690), (30680,7691),
    (61355,0), (61356,0), (61361,0), (61362,0))
  pure val Modes = Set("ok","token","level","null")
  pure val Writable = Set("init","claim","offer","legacy")
  pure def Start(p: str): str = if (p == "nov") "init" else "claim"
  pure val Initial: Set[S] = Set("nov","jul").map(p =>
    Keys.map(k => Keys.map(o =>
      Set("import", Start(p), "legacy").filter(g => g != "legacy" or p == "jul").map(g =>
        {profile: p, ticketKey: k, opKey: o, stage: g, attempt: "none", denied: Set(),
         outcome: "unissued", settled: "open", receipt: "unread"})
    ).flatten()).flatten()).flatten()
  pure def Charge(k: Key): int = k._1 + 4*k._2
  pure def Fits(k: Key): bool = Charge(k) <= 61440
  pure def Readable(k: Key): bool = Charge(k) + 4096 <= 65536
  def Valid(s: S, m: str): bool = m == "ok" or ((s.profile == "nov" or Fault == "level") and m == "level")
  pure def Final(s: S): bool = Set("offer","legacy").contains(s.stage) or (s.profile == "nov" and s.stage == "claim")
  def BudgetOK(s: S): bool = and {
    if (Fault == "ticket" and s.profile == "nov") s.ticketKey._1 <= 61440 else Fits(s.ticketKey),
    if (Fault == "operation" and s.profile == "nov") s.opKey._1 <= 61440 else Fits(s.opKey),
    Fault == "row" or s.ticketKey._1 + s.opKey._1 + 80 <= 61440
  }
  def Accept(s: S, m: str): bool = and {
    not(Fault == "dispatch" and m == "level"),
    Valid(s,m) or (Fault == "pair" and s.stage == "init") or
      (Fault == "open" and s.profile == "jul" and s.stage == "claim") or (Fault == "final" and Final(s)),
    s.stage == "init" or BudgetOK(s) or (Fault == "offer" and s.profile == "jul" and s.stage == "claim")
      or (Fault == "legacy" and s.stage == "legacy")
  }
  def Import(s: S): Edges =
    if (s.stage == "import" and (Fits(s.ticketKey) or Fault == "import") and
        (Fault == "initial" or s.ticketKey._1 + 79 <= 61440))
      Set(("Import", { ...s, attempt: "imported", stage:
        if (Mutation == "Admission") "claim"
        else if (Mutation == "ImportStayed" and s.ticketKey == (5,0)) "import" else Start(s.profile) }))
    else Set()
  def Notify(s: S, good: bool): Edges =
    if (s.stage == "starting") Set(("Notify", { ...s,
      attempt: if (good) "ready" else "badReady",
      stage: if (good or Fault == "ready") "claim" else "starting",
      denied: if (good) s.denied else s.denied.union(Set("starting")) }))
    else Set()
  def Submit(s: S, m: str): Edges =
    if (Writable.contains(s.stage) or (Fault == "bypass" and s.stage == "starting" and m == "ok")) {
      val returns = if (Fault == "lossOnly") Set("lostAfter") else if (Fault == "replyOnly")
        Set("accepted") else Set("lostAfter","accepted")
      if (not(Accept(s,m))) Set(("Submit", { ...s, attempt: m, denied: s.denied.union(Set(s.stage)),
        stage: if (Fault == "spend" and s.stage == "offer") "claim" else s.stage }))
      else if (Final(s)) returns.map(r => ("Submit", { ...s, attempt: m, stage: "committed", outcome: r,
        settled: if (r == "lostAfter") "uncertain" else "confirmed" }))
      else Set(("Submit", { ...s, attempt: m, stage: if (s.stage == "init") "starting" else "offer" }))
    } else Set()
  pure def ReadBack(s: S): Edges =
    if (s.stage == "committed" and Readable(s.ticketKey) and Readable(s.opKey) and s.settled == "uncertain")
      Set("identity","conflict","matched").map(r => ("ReadBack", { ...s, receipt: r,
        settled: if (r == "matched") "verified" else "unresolved" }))
    else Set()
  def Next(s: S): Edges = Set(
    if (Mutation == "ImportDisabled" and s.ticketKey == (5,0)) Set() else Import(s),
    Notify(s,false), if (Fault == "skipReady" and s.attempt == "level") Set() else Notify(s,true),
    Modes.map(m => Submit(s,m)).flatten(), ReadBack(s)
  ).flatten()

  pure def Allowed(s: S, m: str): bool =
    if (s.profile == "jul") m == "ok" else Set("ok","level").contains(m)
  def ProfileSafe(s: S): bool = Modes.forall(m => Valid(s,m) == Allowed(s,m))
  pure def RowFits(s: S): bool = s.ticketKey._1 + s.opKey._1 <= 61360
  pure def ReadableKeys(s: S): bool = Readable(s.ticketKey) and Readable(s.opKey)
  pure def Room(s: S): bool = ReadableKeys(s) and RowFits(s)
  pure def RowSafe(s: S): bool = Set("offer","committed").contains(s.stage) implies RowFits(s)
  pure def RequestExact(s: S, ns: Set[S]): bool = {
    val target = if (s.stage == "init") "starting"
                 else if (s.stage == "claim" and s.profile == "jul") "offer" else "committed"
    Writable.contains(s.stage) implies Set("ok","level","null","token").forall(m =>
      ns.exists(t => t.attempt == m and t.stage == target) == (Allowed(s,m) and (s.stage == "init" or Room(s))))
  }
  pure def SameClient(s: S, t: S): bool =
    s.outcome == t.outcome and s.settled == t.settled and s.receipt == t.receipt
  pure def NoBypass(s: S, t: S): bool = s.stage == "starting" implies
    (SameClient(s,t) and (t.stage == "starting" or (t.stage == "claim" and t.attempt == "ready")))
  pure def InitialFits(s: S): bool = s.ticketKey._1 <= 61361
  pure def ImportSafe(s: S): bool = s.attempt == "imported" implies Readable(s.ticketKey)
  pure def InitialSafe(s: S): bool = s.attempt == "imported" implies InitialFits(s)
  pure def Importable(s: S): bool = s.stage == "import" and InitialFits(s) and Readable(s.ticketKey)
  def ImportEnabled(s: S): bool = Importable(s) implies Import(s).size() > 0
  pure def ReadyViaNext(s: S, ns: Set[S]): bool = s.stage == "starting" implies
    ns.exists(t => t == { ...s, stage: "claim", attempt: "ready" })
  pure def ReadySafe(s: S): bool = s.attempt == "badReady" implies s.stage == "starting"
  def ReadyEnabled(s: S): bool = s.stage == "starting" implies Notify(s,true).exists(e => e._2.stage == "claim")
  pure def OfferSafe(s: S): bool = s.stage == "offer" implies ReadableKeys(s)
  pure def CommitSafe(s: S): bool = s.stage == "committed" implies ReadableKeys(s)
  pure def ReadEnabled(s: S): bool =
    (s.stage == "committed" and s.settled == "uncertain") implies ReadBack(s).size() > 0
  pure def MetadataSafe(s: S, t: S): bool =
    (Modes.contains(t.attempt) and not(Allowed(s,t.attempt))) implies (t.stage == s.stage and SameClient(s,t))
  pure def RejectionSafe(s: S, t: S): bool =
    (Modes.contains(t.attempt) and Writable.contains(s.stage) and
      (not(Allowed(s,t.attempt)) or (s.stage != "init" and not(Room(s))))) implies
      (t.stage == s.stage and SameClient(s,t))
  pure def Once(s: S, t: S): bool = s.stage == "committed" implies t.stage == "committed"
  pure def BothReturns(s: S, ns: Set[S]): bool = (Final(s) and Room(s)) implies
    (if (s.profile == "nov") Set("ok","level") else Set("ok")).forall(m =>
      Set("accepted","lostAfter").forall(r => ns.exists(t => t.attempt == m and t.stage == "committed" and t.outcome == r)))
  pure def Classify(s: S): bool = s.stage == "committed" implies
    (if (s.outcome == "accepted") s.receipt == "unread" and s.settled == "confirmed"
     else s.outcome == "lostAfter" and
       (if (s.receipt == "unread") s.settled == "uncertain"
        else if (s.receipt == "matched") s.settled == "verified"
        else Set("identity","conflict").contains(s.receipt) and s.settled == "unresolved"))
  pure def AllReads(s: S, ns: Set[S]): bool = (s.stage == "committed" and s.settled == "uncertain") implies
    Set("identity","conflict","matched").forall(r => ns.exists(t => t.receipt == r))
  pure def Verified(s: S): bool = s.settled == "verified" implies s.outcome == "lostAfter"
  pure def LookupBeforeVerification(s: S, t: S): bool = (s.settled != "verified" and t.settled == "verified") implies
    (s.settled == "uncertain" and s.receipt == "unread" and t.receipt == "matched" and s.outcome == "lostAfter")
  pure def ReceiptResult(s: S): bool = (s.receipt == "matched" implies s.settled == "verified") and
    (Set("conflict","identity").contains(s.receipt) implies s.settled == "unresolved")
  pure def MissingIsUnresolved(s: S): bool = s.receipt == "absent" implies s.settled == "unresolved"
  pure def NoJointEdge(s: S): bool = not(s.stage == "committed" and s.ticketKey._1+s.opKey._1 == 61360 and
    Charge(s.ticketKey) == 61440 and Charge(s.opKey) == 61440 and s.settled == "verified" and
    Set("claim","offer").subseteq(s.denied))
  pure def NoInitialEdge(s: S): bool = not(s.attempt == "imported" and s.ticketKey._1 == 61361)
  pure def NoReadyRecovery(s: S): bool = not(s.profile == "nov" and s.denied.contains("starting") and s.settled == "verified")
  pure def NoRetryJuly(s: S): bool = not(s.profile == "jul" and Set("claim","offer").subseteq(s.denied)
    and s.receipt == "matched" and s.settled == "verified")
  pure def NoRetryNovember(s: S): bool = not(s.profile == "nov" and Set("init","claim").subseteq(s.denied)
    and s.receipt == "matched" and s.settled == "verified")
  pure def NoTabPair(s: S): bool = not(s.ticketKey == (24003,0) and s.opKey == (24003,0) and s.stage == "committed")
  pure def NoBoundary(s: S): bool = not(Charge(s.ticketKey) == 61440 and s.attempt == "imported")
  pure def NoLegacyRefusal(s: S): bool = not(s.denied.contains("legacy") and not(Readable(s.opKey)) and s.attempt == "ok")
  pure def DatedImport(s: S, t: S): bool =
    (s.stage == "import" and t.stage != "import") implies t.stage == Start(s.profile)
  pure def SuccessfulImport(s: S, t: S): bool =
    (s.stage == "import" and t.attempt == "imported") implies t.stage == Start(s.profile)
  pure def DatedImportEnabled(s: S, ns: Set[S]): bool =
    Importable(s) implies ns.exists(t => t.attempt == "imported" and t.stage == Start(s.profile))
}
