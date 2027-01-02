#!/usr/bin/env bash
# Run the extracted executable and all its children with an empty executable search path.
set -euo pipefail
exe=$(realpath "${1:?installed executable}")
work=$(mktemp -d)
server=
cleanup() {
  if [[ -n $server ]]; then kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; fi
  rm -rf -- "$work"
}
trap cleanup EXIT
mkdir "$work/empty"
cd "$work"
unset TRIAGE_PEER
native() { PATH="$work/empty" "$exe" "$@"; }
for date in 2025-11-25 2026-07-28; do
  for via in stdio http; do
    db="$work/$date-$via.db"
    native peer add "$db" T-7 'Łódź timetable'
    address=$db
    if [[ $via == http ]]; then
      PATH="$work/empty" "$exe" peer http "$date" "$db" >port &
      server=$!
      for ((i=0;i<200;i++)); do
        [[ -s port ]] && break
        kill -0 "$server"
        sleep 0.05
      done
      read -r address <port
      [[ $address =~ ^[0-9]+$ ]]
    fi
    native "$date" "$via" "$address" claim T-7 Ada dispatch <<< $'yes\nyes' >claim
    native "$date" "$via" "$address" check T-7 Ada dispatch 1 'Łódź timetable' >receipt
    grep -Fq '"outcome":"claimed"' claim
    grep -Fq '"outcome":"verified"' receipt
    grep -Fq '"cleanup":"Clean"' receipt
    if [[ -n $server ]]; then kill "$server"; wait "$server" || true; server=; rm port; fi
    echo "$date $via claimed and verified with empty PATH"
  done
done
