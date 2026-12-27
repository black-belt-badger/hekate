#!/usr/bin/env bash
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
c=(cabal)
if [[ -n ${MCP_DEMO_STORE:-} ]]; then c+=("--store-dir=$MCP_DEMO_STORE"); fi
db=$("${c[@]}" path --output-format=json | python3 -c 'import json,sys; print(json.load(sys.stdin)["compiler"]["store-path"]+"/package.db")')
args=(-v0 -XGHC2021 -Wall -Werror -hide-all-packages -package-db "$db"
  -package base -package aeson -package scientific -package text -package bytestring
  -package containers -package deepseq -package base64-bytestring -ipackages/hekate-shared/src
  -ipackages/hekate-client/src -ipackages/hekate-server/src
  -ipackages/hekate-client/examples -ipackages/hekate-server/examples
  -itest/integration/wire -itest/integration/source -itest/integration/source/fixtures -outputdir "$tmp")
export PYTHONPATH="$PWD/test/integration/wire"
ghc --version
compile() {
  # Invalidate any earlier proof before starting the selected compilation.
  if [[ -n ${HEKATE_COMPILED:-} ]]; then : >"$HEKATE_COMPILED"; fi
  ghc "$@"
  if [[ -n ${HEKATE_COMPILED:-} ]]; then
    printf 'compiled %s\n' "$*" >>"$tmp/compilations"
    cp "$tmp/compilations" "$HEKATE_COMPILED"
  fi
}
if [[ ${1:-} == --CleanupBoundary || ${1:-} == --ReplyScope ]]; then
  probe=${1#--}
  compile "${args[@]}" -threaded "packaging/consumer/$probe.hs" -o "$tmp/probe"
  timeout 45 "$tmp/probe" +RTS -N2
  exit
fi
if [[ ${1:-} == --intake-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/intake" test/integration/source/Intake.hs -o "$tmp/intake-test"
  timeout 15 "$tmp/intake-test" +RTS -N2
  if [[ ${1:-} == --intake-only ]]; then exit; fi
fi
if [[ ${1:-} == --approval-binding-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/approval-binding" test/integration/public/ApprovalBinding.hs -o "$tmp/ApprovalBinding"
  timeout 35 "$tmp/ApprovalBinding" +RTS -N2
  if [[ ${1:-} == --approval-binding-only ]]; then exit; fi
fi
if [[ ${1:-} == --handoff-only || ${1:-} == --patch-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/handoff" test/integration/public/Handoff.hs -o "$tmp/Handoff"
  timeout 35 "$tmp/Handoff" +RTS -N2
  if [[ ${1:-} == --handoff-only ]]; then exit; fi
fi
if [[ ${1:-} == --boundary-only ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/boundary" test/mutations/Boundary.hs -o "$tmp/Boundary"
  timeout 15 "$tmp/Boundary" +RTS -N2
  exit
fi
if [[ ${1:-} == --owner-handoff-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/owner-handoff" test/integration/public/OwnerHandoff.hs -o "$tmp/OwnerHandoff"
  timeout 45 "$tmp/OwnerHandoff" +RTS -N2
  if [[ ${1:-} == --owner-handoff-only ]]; then exit; fi
fi
if [[ ${1:-} == --worker-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -rtsopts -threaded -outputdir "$tmp/worker" test/integration/heap/WorkerHeap.hs -o "$tmp/worker-bin"
  for kind in used lazy; do timeout 25 "$tmp/worker-bin" "$kind" +RTS -T -N1; done
  if [[ ${1:-} == --worker-only ]]; then exit; fi
fi
if [[ ${1:-} == --once-only ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/once-obj" test/integration/public/Once.hs -o "$tmp/once"
  timeout 35 "$tmp/once" +RTS -N2
  exit
fi
if [[ ${1:-} == --work-retention-only || ${1:-} != --* ]]; then
  for a in WorkRetention Once; do
    compile "${args[@]}" -threaded -outputdir "$tmp/$a-obj" "test/integration/public/$a.hs" -o "$tmp/$a"
    timeout 35 "$tmp/$a" +RTS -N2
  done
  if [[ ${1:-} == --work-retention-only ]]; then exit; fi
fi
if [[ ${1:-} == --operation-lifecycle-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/operation-lifecycle" test/integration/public/OperationLifecycle.hs -o "$tmp/operation-lifecycle-bin"
  timeout 35 "$tmp/operation-lifecycle-bin" +RTS -N2
  if [[ ${1:-} == --operation-lifecycle-only ]]; then exit; fi
fi
if [[ ${1:-} == --generation-progress-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/generation-progress" test/integration/source/GenerationProgress.hs -o "$tmp/ten"
  timeout 35 "$tmp/ten" +RTS -N2
  if [[ ${1:-} == --generation-progress-only ]]; then exit; fi
fi
if [[ ${1:-} == --agreement-release-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/agreement-release" test/integration/source/AgreementRelease.hs -o "$tmp/nine"
  timeout 30 "$tmp/nine" +RTS -N2
  if [[ ${1:-} == --agreement-release-only ]]; then exit; fi
fi
if [[ ${1:-} == --terms-metadata-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -threaded -outputdir "$tmp/terms-metadata" test/integration/source/TermsMetadata.hs -o "$tmp/eight"
  timeout 25 "$tmp/eight" +RTS -N2
  if [[ ${1:-} == --terms-metadata-only ]]; then exit; fi
fi
if [[ ${1:-} == --cleanup-catalogue-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -package unix -threaded -outputdir "$tmp/cleanup-catalogue" test/integration/source/CleanupCatalogue.hs -o "$tmp/seven"
  timeout 20 "$tmp/seven" +RTS -N2
  if [[ ${1:-} == --cleanup-catalogue-only ]]; then exit; fi
fi
if [[ ${1:-} == --payload-limits-only || ${1:-} != --* ]]; then
  compile "${args[@]}" -package unix -threaded -outputdir "$tmp/payload-limits" test/integration/source/PayloadLimits.hs -o "$tmp/six"
  timeout 20 "$tmp/six" +RTS -N2
  if [[ ${1:-} == --payload-limits-only ]]; then exit; fi
fi

if [[ ${1:-} != --patch-only && ${1:-} != --terms-metadata-wire && ${1:-} != --cleanup-catalogue-wire && ${1:-} != --wire-only && ${1:-} != --cache-lifetime-only && ${1:-} != --cache-lifetime-hs ]]; then
compile "${args[@]}" -threaded -outputdir "$tmp/reg-objects" test/integration/source/Regression.hs -o "$tmp/regression"
timeout 20 "$tmp/regression" +RTS -N2
if [[ ${1:-} == --regression-only ]]; then exit; fi
fi
web=(-package unix -package wai -package warp -package http-types -package case-insensitive)
if [[ ${1:-} != --cache-lifetime-hs ]]; then
compile "${args[@]}" "${web[@]}" -threaded test/integration/wire/Peer.hs -o "$tmp/peer"
fi
patch_checks() {
  compile "${args[@]}" -outputdir "$tmp/public-buyer" packages/hekate-client/examples/Buyer.hs -o "$tmp/Buyer"
  timeout 45 python3 -u test/integration/wire/shared/edges.py "$tmp/peer" > "$out/edges.jsonl"
  timeout 70 python3 -u test/integration/wire/reverse.py "$tmp/peer" > "$out/reverse.jsonl"
  timeout 45 python3 -u test/integration/wire/shared/metadata.py "$tmp/peer" > "$out/metadata.jsonl"
  timeout 45 python3 -u test/integration/wire/owner_handoff.py "$tmp/peer" --roots > "$out/roots.jsonl"
  timeout 135 python3 -u test/integration/wire/owner_handoff.py "$tmp/peer" > "$out/owner_handoff.jsonl"
}
if [[ ${1:-} == --patch-only ]]; then
  out=${2:-"$tmp/records"}
  mkdir -p "$out"
  patch_checks
  wc -l "$out"/{roots,owner_handoff}.jsonl
  exit
fi
if [[ ${1:-} == --terms-metadata-wire ]]; then
  timeout 20 python3 -u test/integration/wire/stdio_cases.py "$tmp/peer"
  timeout 40 python3 -u test/integration/wire/wire_cases.py "$tmp/peer"
  timeout 45 python3 -u test/integration/wire/http_cases.py "$tmp/peer"
  exit
fi
if [[ ${1:-} == --cleanup-catalogue-wire ]]; then
  timeout 40 python3 -u test/integration/wire/wire_helpers.py "$tmp/peer"
  exit
fi
if [[ ${1:-} == --wire-only ]]; then
  exec_mode=--stdio-only
  timeout 18 python3 -u test/integration/wire/wire.py "$tmp/peer" "$exec_mode"
  exit
fi
compile "${args[@]}" -package unix -threaded -outputdir "$tmp/gate" test/integration/source/Output.hs -o "$tmp/output-test"
timeout 5 "$tmp/output-test" +RTS -N2
compile "${args[@]}" -package unix -threaded -outputdir "$tmp/cache-lifetime" test/integration/source/CacheLifetime.hs -o "$tmp/cache-lifetime-test"
timeout 20 "$tmp/cache-lifetime-test" +RTS -N2
if [[ ${1:-} == --cache-lifetime-hs ]]; then exit; fi
compile "${args[@]}" -package unix -threaded -outputdir "$tmp/dr" test/integration/wire/Driver.hs -o "$tmp/driver"
if [[ ${1:-} == --cache-lifetime-only ]]; then
  timeout 30 python3 -u test/integration/wire/cache_lifetime.py "$tmp/peer" --stdio-only
  exit
fi
out=${1:-"$tmp/records"}
mkdir -p "$out"
# Keep the source-level consumers as white-box fixtures. The package boundary
# is tested separately by installed.sh against the source distribution.
compile "${args[@]}" -threaded -outputdir "$tmp/public" test/integration/source/Public.hs -o "$tmp/retest"
timeout 40 "$tmp/retest" +RTS -N2
compile "${args[@]}" -threaded -outputdir "$tmp/inventory" test/integration/source/fixtures/Inventory.hs -o "$tmp/stock"
"$tmp/stock"
compile "${args[@]}" -threaded -outputdir "$tmp/old-checkout" test/integration/source/fixtures/Checkout.hs -o "$tmp/public-app"
mkdir "$tmp/legacy"
cp "$tmp/public-app" "$tmp/legacy/public"
cp test/integration/source/fixtures/public.py "$tmp/legacy/"
(cd "$tmp/legacy"; timeout 40 python3 -u public.py ) > "$out/legacy.log"
timeout 20 python3 -u test/integration/wire/stdio_cases.py "$tmp/peer" > "$out/stdio_cases.jsonl"
if [[ ${2:-} != --stdio-only ]]; then
  patch_checks
  timeout 45 python3 -Bu test/integration/wire/shared/fields.py "$tmp/peer" > "$out/fields.jsonl"
  test "$(wc -l < "$out/fields.jsonl")" = 37
  echo "PASS regression HTTP fields 37"
  timeout 45 python3 -Bu test/integration/wire/shared/http_fields.py "$tmp/peer" > "$out/http-fields.jsonl"
  test "$(wc -l < "$out/http-fields.jsonl")" = 62
  echo "PASS regression July headers and November relay 62"
  compile "${args[@]}" "${web[@]}" -threaded -rtsopts -main-is StreamScope \
    test/integration/wire/StreamScope.hs test/integration/wire/Peer.hs -o "$tmp/stream-scope"
  for n in 1 4; do
    timeout 15 "$tmp/stream-scope" +RTS -N"$n" > "$out/stream-scope-$n.log"
  done
  cmp "$out/stream-scope-1.log" "$out/stream-scope-4.log"
  test "$(wc -l < "$out/stream-scope-1.log")" = 6
  echo "PASS regression July stream shutdown 6"
  timeout 90 python3 -Bu test/integration/wire/shared/versions.py "$tmp/peer" > "$out/versions.jsonl"
  test "$(wc -l < "$out/versions.jsonl")" = 20
  echo "PASS regression HTTP versions"
  timeout 45 python3 -Bu test/integration/wire/methods.py "$tmp/peer" > "$out/methods.jsonl"
  test "$(wc -l < "$out/methods.jsonl")" = 8
  echo "PASS regression Warp methods 8"
  timeout 100 python3 -u test/integration/wire/work_retention.py "$tmp/peer" > "$out/work_retention.jsonl"
  timeout 90 python3 -u test/integration/wire/operation_lifecycle.py "$tmp/peer" > "$out/operation_lifecycle.jsonl"
  timeout 80 python3 -u test/integration/wire/generation_progress.py "$tmp/peer" > "$out/generation_progress.jsonl"
  timeout 65 python3 -u test/integration/wire/agreement_release.py "$tmp/peer" > "$out/agreement_release.jsonl"
  timeout 40 python3 -u test/integration/wire/wire_cases.py "$tmp/peer" > "$out/wire_cases.jsonl"
  timeout 45 python3 -u test/integration/wire/http_cases.py "$tmp/peer" > "$out/http_cases.jsonl"
fi
timeout 45 python3 -u test/integration/wire/wire_helpers.py "$tmp/peer" "${2:-}" > "$out/wire_helpers.jsonl"
timeout 20 python3 -u test/integration/wire/capacity.py "$tmp/peer" > "$out/capacity.jsonl"
if [[ ${2:-} != --stdio-only ]]; then
  timeout 45 python3 -u test/integration/wire/heads.py "$tmp/peer" > "$out/heads.jsonl"
fi
for opt in 0 1; do
  compile "${args[@]}" -O"$opt" -rtsopts -threaded -outputdir "$tmp/sc$opt" test/integration/heap/Scoped.hs -o "$tmp/scoped"
  for kind in step step-force next next-force quote quote-force; do
    timeout 20 "$tmp/scoped" "$kind" +RTS -T -N1
  done | tee "$out/scoped-$opt.log"
  compile "${args[@]}" -O"$opt" -rtsopts -threaded -outputdir "$tmp/tk$opt" test/integration/heap/Tickets.hs -o "$tmp/tickets"
  for kind in clean forced lazy stop both nested; do
    timeout 20 "$tmp/tickets" "$kind" +RTS -T -N1
  done | tee "$out/tickets-$opt.log"
  compile "${args[@]}" -O"$opt" -rtsopts -threaded -outputdir "$tmp/ob$opt" test/integration/heap/Observers.hs -o "$tmp/observer"
  for kind in once ticket read call; do
    timeout 20 "$tmp/observer" "$kind" +RTS -T -N1
  done | tee "$out/observer-$opt.log"
  compile "${args[@]}" -O"$opt" -rtsopts -threaded -outputdir "$tmp/heap$opt" test/integration/heap/Heap.hs -o "$tmp/live"
  for mode in small large forced runs raw waiting; do
    timeout 25 "$tmp/live" "$mode" +RTS -T -N1
  done | tee "$out/heap-$opt.log"
done
compile "${args[@]}" -O1 -rtsopts -threaded -outputdir "$tmp/frag" test/integration/heap/Fragments.hs -o "$tmp/fragments"
timeout 20 "$tmp/fragments" +RTS -T -N1 | tee "$out/fragments.log"
timeout 40 python3 -u test/integration/wire/payload_limits.py "$tmp/peer" "${2:-}" > "$out/payload_limits.jsonl"
cat "$out/payload_limits.jsonl"
if [[ ${2:-} != --stdio-only ]]; then
  timeout 32 python3 -u test/integration/wire/boundaries.py "$tmp/peer" > "$out/boundaries.jsonl"
  cat "$out/boundaries.jsonl"
fi
timeout 40 python3 -u test/integration/wire/cache_lifetime.py "$tmp/peer" "${2:-}" > "$out/cache_lifetime.jsonl"
cat "$out/cache_lifetime.jsonl"
if [[ ${2:-} != --stdio-only ]]; then
  timeout 32 python3 -u test/integration/wire/stream.py "$tmp/peer" > "$out/stream.jsonl"
  cat "$out/stream.jsonl"
fi
compile "${args[@]}" -threaded -outputdir "$tmp/integration" test/integration/source/Integration.hs -o "$tmp/tests"
compile "${args[@]}" -rtsopts -threaded -outputdir "$tmp/retained" test/integration/heap/Retention.hs -o "$tmp/measure"
timeout 20 "$tmp/measure" +RTS -T -N2 | tee "$out/retention.log"
timeout 30 "$tmp/tests" "$out/controlled.jsonl" +RTS -N2
: > "$out/peer.jsonl"
timeout 55 python3 test/integration/wire/peer.py "$tmp/peer" "$out/peer.jsonl" "${2:-}"
timeout 25 python3 -u test/integration/wire/wire.py "$tmp/peer" "${2:-}" > "$out/regression.jsonl"
python3 - "$out/regression.jsonl" <<'PY'
import json,sys
for line in open(sys.argv[1]):
    print("PASS wire",json.loads(line)["case"])
PY
for which in Update Escape; do
  cp "test/integration/compile-fail/$which.hs.fail" "$tmp/$which.hs"
  diag="$out/reject-$which.log"
  rc=0
  ghc "${args[@]}" -fno-code "$tmp/$which.hs" > "$diag" 2>&1 || rc=$?
  if [[ $rc != 1 ]]; then
    echo "unexpected compiler status $rc: $which" >&2
    exit 1
  fi
  if [[ $which == Update ]]; then
    grep -Eq 'record field|record selector' "$diag" || { cat "$diag"; exit 1; }
  else
    grep -q 'Run s' "$diag" && grep -q 'match type' "$diag" || { cat "$diag"; exit 1; }
  fi
  # The same imports and types must work in the scoped neighbour.
  if [[ $which == Update ]]; then
    sed -i 's/^replace k = .*/replace k = k/' "$tmp/$which.hs"
  else
    sed -i 's/link C.newRun/link (\\c -> C.newRun c >> pure ())/' "$tmp/$which.hs"
    sed -i '/^escape options/i escape :: C.Settings -> C.Connection -> IO ((),C.Cleanup)' "$tmp/$which.hs"
  fi
  ghc "${args[@]}" -fno-code "$tmp/$which.hs"
  echo "PASS rejected $which at compile time"
done
