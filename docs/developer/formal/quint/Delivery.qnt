// Owner composes the worker with a separate calling scope.
module Delivery {
  const Fault: str
  const Owner: bool
  type S = { reply: str, signal: str, count: int, notices: int, closing: bool, resource: str,
             joined: bool, reported: bool, during: str, scope: str, reason: str, pending: str,
             hits: int, propagated: str, duringRelease: bool }
  type Edges = Set[(str,S)]
  pure val Initial: Set[S] = Set({reply: "running", signal: "idle", count: 0, notices: 0,
    closing: false, resource: "held", joined: false, reported: false, during: "-", scope: "serving",
    reason: "-", pending: "-", hits: 0, propagated: "-", duringRelease: false})
  def Stop(s: S, shutdown: bool): Edges =
    if (not(s.joined) and not(s.closing) and (shutdown or s.notices < 2)) {
      val t = { ...s, closing: shutdown, notices: if (shutdown) s.notices else s.notices+1,
        during: if (s.resource == "unwinding") (if (shutdown) "shutdown" else "repeat")
                else if (shutdown and s.signal == "queued") "queued" else s.during }
      val again = if (shutdown) "againClose" else "againCancel"
      Set(("Stop",
        if (s.reply == "running") { ...t, reply: "suppressed", signal: if (Fault == "drop") "idle" else "queued" }
        else if (s.reply == "suppressed" and s.resource == "unwinding" and Fault == again)
          { ...t, count: s.count+1, resource: "interrupted" }
        else { ...t, signal: if (shutdown and Fault == "orphan" and s.signal == "queued") "idle" else s.signal,
          reply: if (Fault == "retract" and s.reply == "committed") "running" else s.reply }))
    } else Set()
  pure val Retired = Set("released","failed")
  def Worker(s: S): Edges = Set(
    if (not(Owner) or s.scope == "serving") Stop(s,false) else Set(),
    if (not(Owner) or s.scope == "waiting") Stop(s,true) else Set(),
    if (s.signal == "queued" and not(s.closing and (Fault == "stuck" or (Owner and Fault == "noSend"))))
      Set(("Deliver", { ...s, count: s.count+1, signal: "sent", resource: "unwinding" })) else Set(),
    if (s.resource == "unwinding" and not(Owner and Fault == "stranded" and s.reason == "caller"
        and s.duringRelease and s.hits == 2))
      Retired.filter(r => not(Owner and Fault == "omitFailure" and s.closing and r == "failed"))
        .map(r => ("Release", { ...s, resource: r })) else Set(),
    if (s.reply == "running") Set(("Commit", { ...s, reply: "committed", resource: "released" })) else Set(),
    if (not(s.joined) and (Retired.contains(s.resource) or (Fault == "early" and s.resource == "unwinding"))
        and not(Owner and Fault == "noJoin" and s.closing))
      Set(("Join", { ...s, joined: true, reported: s.resource == "failed" and Fault != "hide" })) else Set()
  ).flatten()
  pure def Pending(why: str): str = if (why == "caller") "original" else "-"
  def Caller(s: S): Edges = Set(
    if (s.scope == "serving")
      Set("truncated","caller").filter(why => not(s.notices == 1 and s.resource == "unwinding"
        and Fault == (if (why == "caller") "noCaller" else "noReader")))
        .map(why => ("Begin", { ...s, scope: "waiting", reason: why, pending: Pending(why) })) else Set(),
    if (s.scope == "waiting" and not(s.joined) and s.hits < 2)
      Set(("Interrupt", { ...s, duringRelease: s.duringRelease or s.resource == "unwinding", hits: s.hits+1,
        pending: if (s.pending == "-" or Fault == "overwrite") (if (s.hits == 0) "first" else "second") else s.pending,
        scope: if (Fault == "escape" and s.resource == "unwinding") "outside" else s.scope })) else Set(),
    if (s.scope == "waiting" and s.joined and Fault != "stall")
      Set(("Finish", { ...s, scope: "outside", propagated: if (Fault == "swallow") "-" else s.pending })) else Set()
  ).flatten()
  def Next(s: S): Edges = if (Owner) Worker(s).union(Caller(s)) else Worker(s)

  pure def Owned(s: S): bool = (s.reply == "suppressed") == Set("queued","sent").contains(s.signal)
  pure def Once(s: S): bool = s.count <= 1 and s.resource != "interrupted"
  pure def Forward(s: S, ns: Set[S]): bool = s.signal == "queued" implies ns.exists(t => t.signal == "sent")
  pure def CanRelease(s: S, ns: Set[S]): bool = s.resource == "unwinding" implies
    Set("released","failed").forall(r => ns.exists(t => t.resource == r))
  pure def CanStop(s: S, ns: Set[S]): bool = (not(s.joined) and not(s.closing)) implies
    (ns.exists(t => t.closing) and (s.notices < 2 implies ns.exists(t => t.notices == s.notices+1)))
  pure def CanJoin(s: S, ns: Set[S]): bool = (not(s.joined) and Retired.contains(s.resource)) implies ns.exists(t => t.joined)
  pure def Settled(s: S): bool = s.joined implies Retired.contains(s.resource)
  pure def Reported(s: S): bool = s.joined implies (s.reported == (s.resource == "failed"))
  pure def Stable(s: S, t: S): bool = s.reply != "running" implies t.reply == s.reply
  pure def NoRepeat(s: S): bool = not(s.joined and s.during == "repeat" and s.resource == "released")
  pure def NoShutdown(s: S): bool = not(s.joined and s.during == "shutdown" and s.resource == "released")
  pure def NoTransfer(s: S): bool = not(s.joined and s.closing and s.notices == 1 and s.during == "queued"
    and s.count == 1 and s.resource == "released")
  pure def NoError(s: S): bool = not(s.joined and s.reported and s.during == "repeat")
  pure def NoCommit(s: S): bool = not(s.joined and s.notices == 2 and s.closing and s.reply == "committed")

  pure def NoEscape(s: S): bool = s.scope == "outside" implies s.joined
  pure def FirstKept(s: S): bool = s.pending ==
    (if (s.reason == "caller") "original" else if (s.hits > 0) "first" else "-")
  pure def Rethrown(s: S): bool = s.scope == "outside" implies s.propagated == s.pending
  pure def EnterScope(s: S, ns: Set[S]): bool = s.scope == "serving" implies
    Set("truncated","caller").forall(why => ns.contains({ ...s, scope: "waiting", reason: why, pending: Pending(why) }))
  pure def CanFinish(s: S, ns: Set[S]): bool =
    (s.scope == "waiting" and s.joined) implies ns.exists(t => t.scope == "outside")
  pure def CanRetire(s: S, ns: Set[S]): bool =
    (s.scope == "waiting" and not(s.joined) and not(s.closing)) implies ns.exists(t => t.closing)
  pure def CanInterrupt(s: S, ns: Set[S]): bool =
    (s.scope == "waiting" and not(s.joined) and s.hits < 2) implies ns.exists(t => t.hits == s.hits+1)
  pure def SameCaller(s: S, t: S): bool = s.scope == t.scope and s.reason == t.reason and s.pending == t.pending
    and s.hits == t.hits and s.propagated == t.propagated and s.duringRelease == t.duringRelease
  pure def CanDeliverO(s: S, ns: Set[S]): bool = (not(s.joined) and s.signal == "queued") implies
    ns.exists(t => SameCaller(s,t) and t.signal == "sent" and t.resource == "unwinding")
  pure def CanReleaseO(s: S, ns: Set[S]): bool = (not(s.joined) and s.resource == "unwinding") implies
    Set("released","failed").forall(r => ns.exists(t => SameCaller(s,t) and t.resource == r and not(t.joined)))
  pure def CanJoinO(s: S, ns: Set[S]): bool = (not(s.joined) and Retired.contains(s.resource)) implies
    ns.exists(t => SameCaller(s,t) and t.joined)
  pure def OwnerLive(s: S, ns: Set[S]): bool = (s.scope == "outside") == (ns.size() == 0)
  pure def NoInterruptedRelease(s: S): bool = not(s.scope == "outside" and s.duringRelease and s.hits == 1
    and s.reason == "truncated" and s.resource == "released" and s.count == 1 and s.closing)
  pure def NoRepeated(s: S): bool = not(s.scope == "outside" and s.hits == 2 and s.reason == "caller" and s.count == 1)
  pure def NoFailed(s: S): bool = not(s.scope == "outside" and s.hits == 2 and s.reported and s.count == 1)
  pure def NoOrdinary(s: S): bool = not(s.scope == "outside" and not(s.duringRelease) and s.hits == 0
    and s.reason == "truncated" and s.count == 1)
}
