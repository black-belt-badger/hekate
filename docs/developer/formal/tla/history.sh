#!/usr/bin/env bash
set -euo pipefail
out=$(realpath -m "$1")
mkdir -p "$out"
cd "$(dirname "$0")"
jar=$(realpath "${TLA2TOOLS:?set TLA2TOOLS}")
echo "cb415ca1d408c5201e7c039921969700e7829451ebc53605b3e500b866e7b04d  $jar" | sha256sum --quiet -c -
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
cp *.tla *.cfg *.diff "$tmp"
cd "$tmp"
tlc() { timeout 240 java -XX:+UseParallelGC -Xmx2g -cp "$jar" tlc2.TLC -workers 1 -fp 7 -cleanup -config "$1" "$2.tla"; }
for model in Reviewed Admission Response Receipt Cleanup; do
  cfg="$model"History.cfg
  prop=$(tail -1 "$cfg" | cut -d' ' -f2)
  tlc "$cfg" "$model" >"$out/$model.log"
  echo "PASS $model $prop"
  patch --quiet --fuzz=0 "$model.tla" "$model.diff"
  status=0
  tlc "$cfg" "$model" >"$out/$model-control.log" || status=$?
  test "$status" = 13
  grep -Fq "Action property $prop is violated" "$out/$model-control.log"
  echo "PASS $model change detected by $prop"
  cp "$OLDPWD/$model.tla" "$model.tla"
done
tlc Shutdown.cfg Shutdown >"$out/Shutdown.log"
echo "PASS shutdown order and completion"
echo 'INVARIANT NoOverlapDone' >>Shutdown.cfg
status=0
tlc Shutdown.cfg Shutdown >"$out/Shutdown-overlap.log" || status=$?
test "$status" = 12
grep -Fq 'Invariant NoOverlapDone is violated' "$out/Shutdown-overlap.log"
echo "PASS overlapping shutdown witness"

# Isolate each predicate so another failing check cannot mask its diagnostic.
check_regression() {
  local model=$1 base=$2 kind=$3 property=$4 change=$5 code=$6 diagnostic=$7
  cp "$OLDPWD/$model.tla" "$model.tla"
  cp "$OLDPWD/$base.cfg" regression.cfg
  echo "$kind $property" >>regression.cfg
  tlc regression.cfg "$model" >"$out/$property.log"
  echo "PASS $model $property"
  patch --quiet --fuzz=0 "$model.tla" "$change.diff"
  local result=0
  tlc regression.cfg "$model" >"$out/$change.log" || result=$?
  test "$result" = "$code"
  grep -Fq "$diagnostic $property is violated" "$out/$change.log"
  echo "PASS $change detected by $property"
}
check_regression Admission AdmissionHistory PROPERTY SuccessfulImport ImportStayed 13 'Action property'
check_regression Admission AdmissionHistory INVARIANT DatedImportEnabled ImportDisabled 12 Invariant
check_regression Shutdown Shutdown PROPERTY StableCallbacks OverlapTicket 13 'Action property'

# Require a concrete four-action publication trace for each schedule.
# TLC exit 12 alone could also mean a different invariant failed.
check_schedules() {
  local folder=$1 first release stop dispose key status step2 step3 log
  mkdir "$out/$folder"
  for first in FALSE TRUE; do
    for release in ok failed; do
      for stop in ok failed; do
        for dispose in ok failed; do
          key="$first-$release-$stop-$dispose"
          log="$out/$folder/$key.log"
          cp "$OLDPWD/Shutdown.cfg" schedule.cfg
          cat >>schedule.cfg <<CFG
PROPERTY StableCallbacks
CONSTANTS StopFirst = $first ReleaseResult = "$release"
          StopResult = "$stop" DisposeResult = "$dispose"
INVARIANT ScheduleAbsent
CFG
          status=0
          tlc schedule.cfg ShutdownSchedule >"$log" || status=$?
          if [[ $status == 0 ]]; then
            grep -Fq 'No error has been found' "$log"
            echo "$key" >>"$out/$folder/missing"
            continue
          fi
          test "$status" = 12
          grep -Fxq 'Error: Invariant ScheduleAbsent is violated.' "$log"
          step2="Finish(\"$release\")"
          step3="Stop(\"$stop\")"
          if [[ $first == TRUE ]]; then
            step2="Stop(\"$stop\")"
            step3="Finish(\"$release\")"
          fi
          grep -Fq "State 2: <$step2 line " "$log"
          grep -Fq "State 3: <$step3 line " "$log"
          grep -Fq "State 4: <Dispose(\"$dispose\") line " "$log"
          grep -Fq "State 5: <Publish line " "$log"
        done
      done
    done
  done
}
cp "$OLDPWD/Shutdown.tla" Shutdown.tla
check_schedules schedules
if [[ -f "$out/schedules/missing" ]]; then
  cat "$out/schedules/missing" >&2
  exit 1
fi
echo 'PASS all 16 shutdown schedules publish the expected ticket'
patch --quiet --fuzz=0 Shutdown.tla MissingSchedules.diff
check_schedules schedules-control
printf '%s\n' TRUE-ok-failed-ok TRUE-ok-failed-failed | cmp - "$out/schedules-control/missing"
echo 'PASS shutdown schedule check detects both missing completions'
