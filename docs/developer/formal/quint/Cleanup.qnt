module Cleanup {
  const Fault: str
  const Mutation: str
  type S = { route: str, phase: str, raw: List[str], recorded: List[str], quarantine: bool,
             traffic: List[str], stop: str, dispose: str, ticket: (bool,str) }
  pure val Empty = (false,"-")
  pure val Modes = Set("ok","lazyOK","raised","deferred")
  pure val Initial: Set[S] = Set("nov","jul","parent404","child404").map(r => {
    route: r, phase: if (r == "child404") "child" else "parent", raw: [], recorded: [],
    quarantine: false, traffic: [], stop: "-", dispose: "-", ticket: Empty })
  def Guard(m: str, site: str): str =
    if (m == "deferred" and Fault == site) "escaped"
    else if (Set("raised","deferred").contains(m)) "failed" else "ok"
  def Release(s: S, m: str): S = {
    val r = Guard(m,s.phase)
    { ...s, raw: s.raw.append(m), recorded: if (r == "escaped") s.recorded else s.recorded.append(r),
      quarantine: s.quarantine or (r == "failed" and (Fault != "forget" or s.phase != "child")),
      phase: if (s.phase == "child") "parent" else "decide" }
  }
  def Publish(s: S): S = {
    val stop = if (Mutation == "Cleanup") s.dispose else s.stop
    val dispose = if (Mutation == "Cleanup") s.stop else s.dispose
    val x = Guard(stop,"stop")
    val y = Guard(dispose,"dispose")
    val outcome = if (x == "failed") (if (y == "failed" and Fault != "both") "BothFailed" else "StopFailed")
                  else if (y == "failed") "DisposalFailed" else "Clean"
    { ...s, phase: "done", stop: stop, dispose: dispose,
      ticket: if (Set(x,y).contains("escaped")) Empty else (s.quarantine,outcome) }
  }
  def Next(s: S): Set[(str,S)] =
    if (Set("child","parent").contains(s.phase)) Modes.map(m => ("Release",Release(s,m)))
    else if (s.phase == "decide") Set(("Decide", { ...s, phase: "stop",
      traffic: if (s.quarantine and Fault != "reuse") []
        else if (Set("parent404","child404").contains(s.route)) ["recover","probe"] else ["probe"] }))
    else if (s.phase == "stop") Modes.map(m => ("Stop", { ...s, stop: m, phase: "dispose" }))
    else if (s.phase == "dispose") Modes.map(m => ("Dispose", { ...s, dispose: m, phase: "publish" }))
    else if (s.phase == "publish") Set(("Publish", Publish(s))) else Set()

  pure def Bad(x: str): bool = Set("raised","deferred").contains(x)
  pure def AnyFailure(s: S): bool = s.raw.indices().exists(i => Bad(s.raw[i]))
  pure def Recorded(s: S): bool =
    s.recorded == s.raw.foldl([], (a,m) => a.append(if (Bad(m)) "failed" else "ok"))
  pure def Quarantine(s: S): bool = s.quarantine == AnyFailure(s)
  pure def NoTraffic(s: S): bool = AnyFailure(s) implies s.traffic == []
  pure def CanUse(s: S): bool =
    (not(AnyFailure(s)) and Set("stop","dispose","publish","done").contains(s.phase)) implies
      s.traffic == (if (Set("nov","jul").contains(s.route)) ["probe"] else ["recover","probe"])
  pure def InOrder(s: S): bool = and {
    s.raw.length() == (if (s.phase == "child") 0 else if (s.phase == "parent") (if (s.route == "child404") 1 else 0)
                       else if (s.route == "child404") 2 else 1),
    Modes.contains(s.stop) == Set("dispose","publish","done").contains(s.phase),
    Modes.contains(s.dispose) == Set("publish","done").contains(s.phase)
  }
  pure def Delivered(s: S): bool = (s.phase == "done") == (s.ticket != Empty)
  pure def Expected(s: S): (bool,str) = (AnyFailure(s),
    if (Bad(s.stop) and Bad(s.dispose)) "BothFailed" else if (Bad(s.stop)) "StopFailed"
    else if (Bad(s.dispose)) "DisposalFailed" else "Clean")
  pure def Exact(s: S): bool = s.ticket != Empty implies s.ticket == Expected(s)
  pure def Advances(s: S, ns: Set[S]): bool = s.phase != "done" implies ns.exists(t => t.phase != s.phase)
  pure def AllModes(s: S, ns: Set[S]): bool = Set("ok","lazyOK","raised","deferred").forall(m => and {
    Set("child","parent").contains(s.phase) implies ns.exists(t => t.raw == s.raw.append(m)),
    s.phase == "stop" implies ns.exists(t => t.stop == m),
    s.phase == "dispose" implies ns.exists(t => t.dispose == m)
  })
  pure def NoRepair(s: S): bool = not(s.phase == "done" and s.route == "child404" and s.traffic == ["recover","probe"]
    and s.ticket == (false,"Clean"))
  pure def NoCombined(s: S): bool = not(s.phase == "done" and s.route == "child404" and s.raw == ["deferred","lazyOK"]
    and s.stop == "deferred" and s.dispose == "deferred" and s.ticket == (true,"BothFailed"))
  pure def NoJuly(s: S): bool = not(s.phase == "done" and s.route == "jul" and s.raw == ["lazyOK"]
    and s.traffic == ["probe"] and s.ticket == (false,"Clean"))
  pure def PublishFromHistory(s: S, t: S): bool = and {
    s.phase == "publish" implies t.ticket == Expected(s),
    Set("dispose","publish","done").contains(s.phase) implies s.stop == t.stop,
    Set("publish","done").contains(s.phase) implies s.dispose == t.dispose,
    s.phase == "done" implies s.ticket == t.ticket
  }
}
