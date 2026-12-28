// ShutdownSchedule selects a ticket and an ordering on the same relation.
module Shutdown {
  const Mutation: str
  const StopFirst: bool
  const ReleaseResult: str
  const StopResult: str
  const DisposeResult: str
  type S = { release: str, stop: str, dispose: str, ticket: List[str], overlapped: bool }
  pure val Outcomes = Set("ok", "failed")
  pure val Initial: Set[S] = Set({release: "active", stop: "-", dispose: "-", ticket: [], overlapped: false})

  pure def Complete(s: S): bool = Outcomes.contains(s.release) and Outcomes.contains(s.stop)
  def Next(s: S): Set[(str, S)] = {
    val swap = Mutation == "OverlapTicket" and s.overlapped
    val stop = if (swap) s.dispose else s.stop
    val dispose = if (swap) s.stop else s.dispose
    union(
      if (s.release == "active")
        Outcomes.filter(r => not(Mutation == "MissingSchedules" and s.stop == "failed" and r == "ok"))
          .map(r => ("Finish", { ...s, release: r })) else Set(),
      if (s.stop == "-") Outcomes.map(x => ("Stop", { ...s, stop: x, overlapped: s.release == "active" })) else Set()
    ).union(
      if (Complete(s) and s.dispose == "-") Outcomes.map(x => ("Dispose", { ...s, dispose: x })) else Set()
    ).union(
      if (Outcomes.contains(s.dispose) and s.ticket == [])
        Set(("Publish", { ...s, stop: stop, dispose: dispose, ticket: [s.release, stop, dispose] }))
      else Set()
    )
  }
  pure def Order(s: S): bool = Outcomes.contains(s.dispose) implies Complete(s)
  pure def Record(s: S): bool = s.ticket != [] implies
    (Outcomes.contains(s.dispose) and s.ticket == [s.release, s.stop, s.dispose])
  pure def CanFinish(s: S, successors: Set[S]): bool = s.ticket == [] implies successors.size() > 0
  pure def NoOverlapDone(s: S): bool = not(s.overlapped and s.ticket == ["failed", "failed", "failed"])
  pure def StableCallbacks(s: S, t: S): bool = and {
    s.release != "active" implies t.release == s.release,
    s.stop != "-" implies t.stop == s.stop,
    s.dispose != "-" implies t.dispose == s.dispose,
    s.ticket != [] implies t == s,
    (s.ticket == [] and t.ticket != []) implies t.ticket == [s.release, s.stop, s.dispose],
  }
  def ScheduleAbsent(s: S): bool = not(s.overlapped == StopFirst and
    s.ticket == [ReleaseResult, StopResult, DisposeResult])
}
