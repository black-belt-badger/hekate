--------------------------- MODULE ShutdownSchedule ---------------------------
EXTENDS Shutdown
CONSTANTS StopFirst, ReleaseResult, StopResult, DisposeResult

(* A counterexample is a published ticket in the requested completion order. *)
ScheduleAbsent == ~(overlapped = StopFirst /\
                    ticket = <<ReleaseResult, StopResult, DisposeResult>>)
===============================================================================
