module Response {
  const Fault: str
  const Mutation: str
  // Each journal item contains the admission id, answer and retirement bit.
  type S = { date: str, phase: str, input: str, active: int, attempts: int, actual: List[str],
             journal: List[(int,str,bool)], busy: bool, result: str, released: int }
  pure val Outcomes = Set("ok","lost","invalid","expired","release","noHead")
  pure val Initial: Set[S] = Set("nov","jul").map(d => {date: d, phase: "issued", input: "-",
    active: 0, attempts: 0, actual: [], journal: [], busy: false, result: "-", released: 0})
  pure def Failed(s: S): bool = s.actual.length() > 0 and s.actual[s.actual.length()-1] != "ok"
  def Next(s: S): Set[(str,S)] = Set(
    if (s.phase == "issued") Set("head","eager","deferred").map(h => ("Open", { ...s,
      input: h, phase: if (h == "head") "reading" else "done",
      result: if (h == "head") "-" else if (Fault == "lazy" and h == "deferred") "unreadable" else "transport" }))
    else Set(),
    if (s.phase == "reading" and s.date == "nov" and s.attempts < 2 and not(Fault == "noSecond" and s.attempts == 1)
        and (s.active == 0 or Fault == "overlap") and not(s.busy) and (not(Failed(s)) or Fault == "again"))
      Set(("Admit", { ...s, attempts: s.attempts+1, active: s.attempts+1 })) else Set(),
    if (s.phase == "reading" and s.active != 0 and not(s.busy)) Set(("Overlap", { ...s, busy: true })) else Set(),
    if (s.active != 0) Outcomes.map(x => ("Finish", { ...s, active: 0, actual: s.actual.append(x),
      journal: s.journal.append((if (Fault == "cross" and s.active == 2) 1 else s.active, x, x != "noHead")),
      busy: if (Mutation == "Response" and s.phase == "reading" and s.active == 2 and x == "ok") not(s.busy) else s.busy }))
    else Set(),
    if (s.phase == "reading") Set(("Close", { ...s, phase: "joining",
      released: if (Fault == "early" and s.attempts == 1) 1 else s.released })) else Set(),
    if (s.phase == "joining" and (s.active == 0 or Fault == "escape")) Set(("Settle", { ...s, phase: "done", released: 1,
      result: if (Failed(s) and Fault != "forget") s.actual[s.actual.length()-1]
              else if (s.busy and Fault != "ignoreBusy") "busy" else "ok" })) else Set(),
    if (s.date == "nov" and s.input == "head" and Set("joining","done").contains(s.phase))
      Set(("Late", if (Fault == "late" and s.phase == "joining" and s.attempts == 0) { ...s, attempts: 1, active: 1 }
        else { ...s, busy: if (Fault == "retouch" and s.phase == "done" and Failed(s)) not(s.busy)
          else if (Fault == "lateMark" and s.phase == "joining" and s.active != 0) true else s.busy }))
    else Set()
  ).flatten()

  pure def Usable(s: S): bool = Set("eager","deferred").contains(s.input) implies
    (s.phase == "done" and s.result == "transport" and s.released == 0 and s.attempts == 0)
  pure def BeforeSettlement(s: S): bool = s.phase != "done" implies s.released == 0
  pure def Joined(s: S): bool = s.phase == "done" implies (s.active == 0 and s.released == (if (s.input == "head") 1 else 0))
  pure def OneAtATime(s: S): bool = and {
    s.attempts == s.actual.length() + (if (s.active == 0) 0 else 1),
    s.attempts <= 2, s.date == "jul" implies s.attempts == 0, s.active != 0 implies s.active == s.attempts
  }
  pure def Attributed(s: S): bool = s.actual.length() == s.journal.length() and
    s.actual.indices().forall(i => s.journal[i] == (i+1, s.actual[i], s.actual[i] != "noHead"))
  pure def StopOnError(s: S): bool = s.actual.indices().forall(i => s.actual[i] != "ok" implies s.attempts == i+1)
  pure def Verdict(s: S): bool = (s.phase == "done" and s.input == "head") implies
    (if (s.actual.indices().exists(i => s.actual[i] != "ok"))
      s.actual.indices().forall(i => s.actual[i] != "ok" implies s.result == s.actual[i])
     else s.result == (if (s.busy) "busy" else "ok"))
  pure def Available(s: S, ns: Set[S]): bool = and {
    s.phase == "issued" implies Set("eager","deferred","head").forall(h => ns.exists(t => t.input == h)),
    s.phase == "reading" implies ns.exists(t => t.phase == "joining"),
    (s.phase == "reading" and s.active != 0 and not(s.busy)) implies ns.exists(t => t.busy and t.attempts == s.attempts),
    s.active != 0 implies Set("ok","lost","invalid","expired","release","noHead").forall(x =>
      ns.exists(t => t.actual == s.actual.append(x) and t.active == 0)),
    (s.phase == "reading" and s.date == "nov" and s.active == 0 and not(s.busy) and s.attempts < 2 and
      s.actual.indices().forall(i => s.actual[i] == "ok")) implies
        ns.exists(t => t.attempts == s.attempts+1 and t.active == s.attempts+1),
    (s.phase == "joining" and s.active == 0) implies ns.exists(t => t.phase == "done")
  }
  pure def Closed(s: S, t: S): bool = Set("joining","done").contains(s.phase) implies s.attempts == t.attempts
  pure def JoinFrozen(s: S, t: S): bool =
    (s.phase == "joining" or t.phase == "joining") implies (s.attempts == t.attempts and s.busy == t.busy)
  pure def Stable(s: S, t: S): bool = s.phase == "done" implies s == t
  pure def NoTwo(s: S): bool = not(s.phase == "done" and s.actual == ["ok","ok"] and s.result == "ok")
  pure def NoBusy(s: S): bool = not(s.phase == "done" and s.busy and s.result == "busy")
  pure def NoExpiry(s: S): bool = not(s.phase == "done" and s.busy and s.result == "expired")
  pure def NoJoin(s: S): bool = not(s.phase == "joining" and s.active == 2)
  pure def NoMissing(s: S): bool = not(s.phase == "done" and s.input == "deferred" and s.date == "jul")
  pure def RetainOverlap(s: S, t: S): bool = s.busy implies t.busy
}
