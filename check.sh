#!/usr/bin/env bash
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
c=(cabal)
if [[ -n ${MCP_DEMO_STORE:-} ]]; then c+=("--store-dir=$MCP_DEMO_STORE"); fi
db=$("${c[@]}" path --output-format=json | python3 -c 'import json,sys; print(json.load(sys.stdin)["compiler"]["store-path"]+"/package.db")')
args=(-v0 -XGHC2021 -Wall -Werror -hide-all-packages -package-db "$db"
  -package base -package aeson -package scientific -package text -package bytestring
  -package containers -package deepseq -package base64-bytestring -isrc -iexamples -ichecks -ichecks/fixtures -outputdir "$tmp")
ghc --version
compile() {
  ghc "$@"
  if [[ -n ${HEKATE_COMPILED:-} ]]; then
    printf 'compiled %s\n' "$*" >>"$HEKATE_COMPILED"
  fi
}
if [[ ${1:-} == --CleanupBoundary || ${1:-} == --ReplyScope ]]; then
  probe=${1#--}
  compile "${args[@]}" -threaded "checks/$probe.hs" -o "$tmp/probe"
  timeout 45 "$tmp/probe" +RTS -N2
  exit
fi
if [[ ${1:-} == --intake-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/intake" checks/Intake.hs -o "$tmp/intake-test"
  timeout 15 "$tmp/intake-test" +RTS -N2
  if [[ ${1:-} == --intake-only ]]; then exit; fi
fi
if [[ ${1:-} == --fourteen-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/fourteen" checks/Fourteen.hs -o "$tmp/Fourteen"
  timeout 35 "$tmp/Fourteen" +RTS -N2
  if [[ ${1:-} == --fourteen-only ]]; then exit; fi
fi
if [[ ${1:-} == --handoff-only || ${1:-} == --patch-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/handoff" checks/Handoff.hs -o "$tmp/Handoff"
  timeout 35 "$tmp/Handoff" +RTS -N2
  if [[ ${1:-} == --handoff-only ]]; then exit; fi
fi
if [[ ${1:-} == --boundary-only ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/boundary" checks/Boundary.hs -o "$tmp/Boundary"
  timeout 15 "$tmp/Boundary" +RTS -N2
  exit
fi
if [[ ${1:-} == --thirteen-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/thirteen" checks/Thirteen.hs -o "$tmp/Thirteen"
  timeout 45 "$tmp/Thirteen" +RTS -N2
  if [[ ${1:-} == --thirteen-only ]]; then exit; fi
fi
if [[ ${1:-} == --worker-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -rtsopts -threaded -outputdir "$tmp/worker" checks/WorkerHeap.hs -o "$tmp/worker-bin"
  for kind in used lazy; do timeout 25 "$tmp/worker-bin" "$kind" +RTS -T -N1; done
  if [[ ${1:-} == --worker-only ]]; then exit; fi
fi
if [[ ${1:-} == --once-only ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/once-obj" checks/Once.hs -o "$tmp/once"
  timeout 35 "$tmp/once" +RTS -N2
  exit
fi
if [[ ${1:-} == --twelve-only || ${1:-} != --* ]]; then
  for a in Twelve Once; do
    compile "${args[@]}" -threaded -outputdir "$tmp/$a-obj" "checks/$a.hs" -o "$tmp/$a"
    timeout 35 "$tmp/$a" +RTS -N2
  done
  if [[ ${1:-} == --twelve-only ]]; then exit; fi
fi
if [[ ${1:-} == --eleven-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/eleven" checks/Eleven.hs -o "$tmp/eleven-bin"
  timeout 35 "$tmp/eleven-bin" +RTS -N2
  if [[ ${1:-} == --eleven-only ]]; then exit; fi
fi
if [[ ${1:-} == --tenth-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/tenth" checks/Tenth.hs -o "$tmp/ten"
  timeout 35 "$tmp/ten" +RTS -N2
  if [[ ${1:-} == --tenth-only ]]; then exit; fi
fi
if [[ ${1:-} == --ninth-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/ninth" checks/Ninth.hs -o "$tmp/nine"
  timeout 30 "$tmp/nine" +RTS -N2
  if [[ ${1:-} == --ninth-only ]]; then exit; fi
fi
if [[ ${1:-} == --eighth-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/eighth" checks/Eighth.hs -o "$tmp/eight"
  timeout 25 "$tmp/eight" +RTS -N2
  if [[ ${1:-} == --eighth-only ]]; then exit; fi
fi
if [[ ${1:-} == --seventh-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -package unix -threaded -outputdir "$tmp/seventh" checks/Seventh.hs -o "$tmp/seven"
  timeout 20 "$tmp/seven" +RTS -N2
  if [[ ${1:-} == --seventh-only ]]; then exit; fi
fi
if [[ ${1:-} == --sixth-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -package unix -threaded -outputdir "$tmp/sixth" checks/Sixth.hs -o "$tmp/six"
  timeout 20 "$tmp/six" +RTS -N2
  if [[ ${1:-} == --sixth-only ]]; then exit; fi
fi

if [[ ${1:-} != --patch-only && ${1:-} != --eighth-wire && ${1:-} != --seventh-wire && ${1:-} != --wire-only && ${1:-} != --fifth-only && ${1:-} != --fifth-hs ]]; then
compile "${args[@]}" -threaded -outputdir "$tmp/reg-objects" checks/Regression.hs -o "$tmp/regression"
timeout 20 "$tmp/regression" +RTS -N2
if [[ ${1:-} == --regression-only ]]; then exit; fi
fi
web=(-package unix -package wai -package warp -package http-types -package case-insensitive)
if [[ ${1:-} != --fifth-hs ]]; then
compile "${args[@]}" "${web[@]}" -threaded examples/Peer.hs -o "$tmp/peer"
fi
patch_checks() {
  compile "${args[@]}" -outputdir "$tmp/public-buyer" examples/Buyer.hs -o "$tmp/Buyer"
  timeout 45 python3 -u checks/edges.py "$tmp/peer" > "$out/edges.jsonl"
  timeout 70 python3 -u checks/reverse.py "$tmp/peer" > "$out/reverse.jsonl"
  timeout 45 python3 -u checks/metadata.py "$tmp/peer" > "$out/metadata.jsonl"
  timeout 45 python3 -u checks/thirteen.py "$tmp/peer" --roots > "$out/roots.jsonl"
  timeout 135 python3 -u checks/thirteen.py "$tmp/peer" > "$out/thirteen.jsonl"
}
if [[ ${1:-} == --patch-only ]]; then
  out=${2:-"$tmp/records"}
  mkdir -p "$out"
  patch_checks
  wc -l "$out"/{roots,thirteen}.jsonl
  exit
fi
if [[ ${1:-} == --eighth-wire ]]; then
  timeout 20 python3 -u checks/stdio_cases.py "$tmp/peer"
  timeout 40 python3 -u checks/wire_cases.py "$tmp/peer"
  timeout 45 python3 -u checks/http_cases.py "$tmp/peer"
  exit
fi
if [[ ${1:-} == --seventh-wire ]]; then
  timeout 40 python3 -u checks/seventh.py "$tmp/peer"
  exit
fi
if [[ ${1:-} == --wire-only ]]; then
  exec_mode=--stdio-only
  timeout 18 python3 -u checks/wire.py "$tmp/peer" "$exec_mode"
  exit
fi
compile "${args[@]}" -package unix -threaded -outputdir "$tmp/gate" checks/Output.hs -o "$tmp/output-test"
timeout 5 "$tmp/output-test" +RTS -N2
compile "${args[@]}" -package unix -threaded -outputdir "$tmp/fifth" checks/Fifth.hs -o "$tmp/fifth-test"
timeout 20 "$tmp/fifth-test" +RTS -N2
if [[ ${1:-} == --fifth-hs ]]; then exit; fi
compile "${args[@]}" -package unix -threaded -outputdir "$tmp/dr" examples/Driver.hs -o "$tmp/driver"
if [[ ${1:-} == --fifth-only ]]; then
  timeout 30 python3 -u checks/fifth.py "$tmp/peer" --stdio-only
  exit
fi
out=${1:-"$tmp/records"}
mkdir -p "$out"
# Keep the historical consumers as white-box fixtures. The package boundary
# is tested separately by installed.sh against the source distribution.
compile "${args[@]}" -threaded -outputdir "$tmp/public" checks/Public.hs -o "$tmp/retest"
timeout 40 "$tmp/retest" +RTS -N2
compile "${args[@]}" -threaded -outputdir "$tmp/inventory" checks/fixtures/Inventory.hs -o "$tmp/stock"
"$tmp/stock"
compile "${args[@]}" -threaded -outputdir "$tmp/old-checkout" checks/fixtures/Checkout.hs -o "$tmp/public-app"
mkdir "$tmp/legacy"
cp "$tmp/public-app" "$tmp/legacy/public"
cp checks/public.py "$tmp/legacy/"
(cd "$tmp/legacy"; timeout 40 python3 -u public.py ) > "$out/legacy.log"
timeout 20 python3 -u checks/stdio_cases.py "$tmp/peer" > "$out/stdio_cases.jsonl"
if [[ ${2:-} != --stdio-only ]]; then
  patch_checks
  timeout 45 python3 -Bu checks/fields.py "$tmp/peer" > "$out/fields.jsonl"
  test "$(wc -l < "$out/fields.jsonl")" = 37
  echo "PASS v14.7 HTTP fields 37"
  timeout 45 python3 -Bu checks/http_fields.py "$tmp/peer" > "$out/http-fields.jsonl"
  test "$(wc -l < "$out/http-fields.jsonl")" = 62
  echo "PASS v14.8 July headers and November relay 62"
  compile "${args[@]}" "${web[@]}" -threaded -rtsopts -main-is StreamScope \
    checks/StreamScope.hs examples/Peer.hs -o "$tmp/stream-scope"
  for n in 1 4; do
    timeout 15 "$tmp/stream-scope" +RTS -N"$n" > "$out/stream-scope-$n.log"
  done
  cmp "$out/stream-scope-1.log" "$out/stream-scope-4.log"
  test "$(wc -l < "$out/stream-scope-1.log")" = 6
  echo "PASS v14.10 July stream shutdown 6"
  timeout 90 python3 -Bu checks/versions.py "$tmp/peer" > "$out/versions.jsonl"
  test "$(wc -l < "$out/versions.jsonl")" = 20
  echo "PASS v14.12 HTTP versions"
  timeout 45 python3 -Bu checks/methods.py "$tmp/peer" > "$out/methods.jsonl"
  test "$(wc -l < "$out/methods.jsonl")" = 8
  echo "PASS v14.10 Warp methods 8"
  timeout 100 python3 -u checks/twelve.py "$tmp/peer" > "$out/twelve.jsonl"
  timeout 90 python3 -u checks/eleven.py "$tmp/peer" > "$out/eleven.jsonl"
  timeout 80 python3 -u checks/tenth.py "$tmp/peer" > "$out/tenth.jsonl"
  timeout 65 python3 -u checks/ninth.py "$tmp/peer" > "$out/ninth.jsonl"
  timeout 40 python3 -u checks/wire_cases.py "$tmp/peer" > "$out/wire_cases.jsonl"
  timeout 45 python3 -u checks/http_cases.py "$tmp/peer" > "$out/http_cases.jsonl"
fi
timeout 45 python3 -u checks/seventh.py "$tmp/peer" "${2:-}" > "$out/seventh.jsonl"
timeout 20 python3 -u checks/capacity.py "$tmp/peer" > "$out/capacity.jsonl"
if [[ ${2:-} != --stdio-only ]]; then
  timeout 45 python3 -u checks/heads.py "$tmp/peer" > "$out/heads.jsonl"
fi
for opt in 0 1; do
  compile "${args[@]}" -O"$opt" -rtsopts -threaded -outputdir "$tmp/sc$opt" checks/Scoped.hs -o "$tmp/scoped"
  for kind in step step-force next next-force quote quote-force; do
    timeout 20 "$tmp/scoped" "$kind" +RTS -T -N1
  done | tee "$out/scoped-$opt.log"
  compile "${args[@]}" -O"$opt" -rtsopts -threaded -outputdir "$tmp/tk$opt" checks/Tickets.hs -o "$tmp/tickets"
  for kind in clean forced lazy stop both nested; do
    timeout 20 "$tmp/tickets" "$kind" +RTS -T -N1
  done | tee "$out/tickets-$opt.log"
  compile "${args[@]}" -O"$opt" -rtsopts -threaded -outputdir "$tmp/ob$opt" checks/Observers.hs -o "$tmp/observer"
  for kind in once ticket read call; do
    timeout 20 "$tmp/observer" "$kind" +RTS -T -N1
  done | tee "$out/observer-$opt.log"
  compile "${args[@]}" -O"$opt" -rtsopts -threaded -outputdir "$tmp/heap$opt" checks/Heap.hs -o "$tmp/live"
  for mode in small large forced runs raw waiting; do
    timeout 25 "$tmp/live" "$mode" +RTS -T -N1
  done | tee "$out/heap-$opt.log"
done
compile "${args[@]}" -O1 -rtsopts -threaded -outputdir "$tmp/frag" checks/Fragments.hs -o "$tmp/fragments"
timeout 20 "$tmp/fragments" +RTS -T -N1 | tee "$out/fragments.log"
timeout 40 python3 -u checks/sixth.py "$tmp/peer" "${2:-}" > "$out/sixth.jsonl"
cat "$out/sixth.jsonl"
if [[ ${2:-} != --stdio-only ]]; then
  timeout 32 python3 -u checks/boundaries.py "$tmp/peer" > "$out/boundaries.jsonl"
  cat "$out/boundaries.jsonl"
fi
timeout 40 python3 -u checks/fifth.py "$tmp/peer" "${2:-}" > "$out/fifth.jsonl"
cat "$out/fifth.jsonl"
if [[ ${2:-} != --stdio-only ]]; then
  timeout 32 python3 -u checks/stream.py "$tmp/peer" > "$out/stream.jsonl"
  cat "$out/stream.jsonl"
fi
compile "${args[@]}" -threaded -outputdir "$tmp/integration" checks/Integration.hs -o "$tmp/tests"
compile "${args[@]}" -rtsopts -threaded -outputdir "$tmp/retained" checks/Retention.hs -o "$tmp/measure"
timeout 20 "$tmp/measure" +RTS -T -N2 | tee "$out/retention.log"
timeout 30 "$tmp/tests" "$out/controlled.jsonl" +RTS -N2
: > "$out/peer.jsonl"
timeout 55 python3 checks/peer.py "$tmp/peer" "$out/peer.jsonl" "${2:-}"
timeout 25 python3 -u checks/wire.py "$tmp/peer" "${2:-}" > "$out/regression.jsonl"
python3 - "$out/regression.jsonl" <<'PY'
import json,sys
for line in open(sys.argv[1]):
    print("PASS wire",json.loads(line)["case"])
PY
for which in Update Escape; do
  cp "checks/$which.hs.fail" "$tmp/$which.hs"
  if ghc "${args[@]}" -fno-code "$tmp/$which.hs" > "$tmp/diag" 2>&1; then
    echo "unexpected acceptance: $which" >&2
    exit 1
  fi
  if [[ $which == Update ]]; then
    grep -Eq 'record field|record selector' "$tmp/diag" || { cat "$tmp/diag"; exit 1; }
  else
    grep -q 'Run s' "$tmp/diag" && grep -q 'match type' "$tmp/diag" || { cat "$tmp/diag"; exit 1; }
  fi
  echo "PASS rejected $which at compile time"
done
