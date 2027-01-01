#!/usr/bin/env bash
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
unset PYTHONOPTIMIZE
out=$(realpath -m -- "${1:?supply a fresh output directory under existing package evidence}")
cd "$(dirname "$0")/../.."
case "$out/" in "$PWD/"*) echo "choose an external directory" >&2; exit 2;; esac
mkdir -- "$out"
echo "Installed evidence in $out"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
packaging/haskell/projects "$(dirname "$out")" "$tmp" "$out" joint
store=$(cabal path --output-format=json | packaging/haskell/projects --store-package-db)
db="$tmp/joint/dist-newstyle/packagedb/ghc-$(ghc --numeric-version)"
mkdir "$tmp"/{buyer-src,seller-src,probes}
cp "$tmp"/joint/hekate-client/examples/{Buyer,Checkout}.hs "$tmp/buyer-src"
cp "$tmp"/joint/hekate-server/examples/{Seller,SellerPolicy}.hs "$tmp/seller-src"
cp "$tmp"/{buyer-src/Checkout,seller-src/SellerPolicy}.hs test/integration/public/*.hs \
  test/integration/heap/{Retain,WorkerHeap,HistoryHeap,ReviewHeap,ChildHeap,HeapDelta}.hs packaging/consumer/{Callbacks,Diagnostics}.hs "$tmp/probes"
cp packaging/consumer/*.hs "$tmp"
cp packaging/consumer/{duplicate-readiness-id,cancel-metadata-fault,booking-fault,owner-fault} "$tmp"
packaging/haskell/install-consumer-drivers "$tmp" conversations booking callback-results cancel-metadata readiness owner-scope
owner_results_plan="$PWD/packaging/haskell/owner-results/stack.yaml"
cd "$tmp"
args=(-v0 -XGHC2021 -Wall -Werror -hide-all-packages -package-db "$store" -package-db "$db"
  -package hekate-shared -package hekate-client -package hekate-server -package base -package text -package deepseq -package aeson -package bytestring -threaded)
(cd buyer-src; ghc "${args[@]}" Buyer.hs -o ../buyer)
(cd seller-src; ghc "${args[@]}" Seller.hs -o ../seller)
timeout 45 ./hekate-conversations ./buyer ./seller
for pair in ReadyHost:readiness CancelHost:cancel_metadata Booking:booking; do
  host=${pair%:*}; probe=${pair#*:}
  ghc "${args[@]}" -rtsopts -outputdir "$host-obj" "$host.hs" -o "$host"
  for n in 1 4; do
    trace="$out/$probe-$n.jsonl"
    if [[ $host == ReadyHost ]]; then
      timeout 60 ./hekate-readiness "./$host" "$n" >"$trace"
      # Exercise both the synchronous probe and a reply drained after the final batch.
      for id in 5 2; do
        log="$out/duplicate-readiness-id-$id-$n"
        status=0
        DUPLICATE_ID=$id timeout 60 ./hekate-readiness ./duplicate-readiness-id "$n" >"$log.out" 2>"$log.err" || status=$?
        [[ $status == 1 && ! -s $log.out ]]
        grep -Fq 'duplicate readiness reply id' "$log.err"
      done
    elif [[ $host == CancelHost ]]; then
      timeout 60 ./hekate-cancel-metadata "./$host" "$n" >"$trace"
      for fault in fence duplicate duplicate-envelope duplicate-text escaped-text subscription; do
        case "$fault" in
          fence) rows=0; reason='"id": expected 2, got 4' ;;
          duplicate) rows=0; reason='unexpected cancellation replies' ;;
          duplicate-envelope) rows=0; reason='duplicate cancel metadata reply jsonrpc' ;;
          duplicate-text|escaped-text) rows=0; reason='duplicate cancel metadata reply text' ;;
          subscription) rows=32; reason='unexpected cancellation verdict ("jul","badSubscriptionBool"' ;;
        esac
        log="$out/cancel-$fault-$n"
        status=0
        CANCEL_FAULT=$fault timeout 60 ./hekate-cancel-metadata ./cancel-metadata-fault "$n" >"$log.out" 2>"$log.err" || status=$?
        [[ $status == 1 ]]
        grep -Fq "$reason" "$log.err"
        head -n "$rows" "$trace" | cmp - "$log.out"
      done
    else
      timeout 60 ./hekate-booking "./$host" "$n" >"$trace"
      for fault in barrier duplicate-text held overflow hex-zero; do
        case "$fault" in
          barrier) reason='"id": expected Number 2.0, got Number 9.0' ;;
          duplicate-text) reason='duplicate booking reply text' ;;
          held) reason='unexpected booking cleanup' ;;
          overflow) reason='unexpected booking cleanup' ;;
          hex-zero) reason='invalid booking diagnostics' ;;
        esac
        log="$out/booking-$fault-$n"
        status=0
        BOOKING_FAULT=$fault timeout 60 ./hekate-booking ./booking-fault "$n" >"$log.out" 2>"$log.err" || status=$?
        [[ $status == 1 && ! -s $log.out ]]
        grep -Fq "$reason" "$log.err"
      done
    fi
    case "$host" in ReadyHost) count=30;; CancelHost) count=36;; Booking) count=26;; esac
    test "$(wc -l <"$trace")" = "$count"
    sed "s/^/$probe-$n /" "$trace"
  done
  if [[ $host != ReadyHost ]]; then cmp "$out/$probe-1.jsonl" "$out/$probe-4.jsonl"; fi
  echo "PASS regression $probe"
done
ghc "${args[@]}" -rtsopts -outputdir owner-obj OwnerScope.hs -o owner
timeout 90 ./hekate-owner-scope ./owner >"$out/owner.jsonl"
test "$(wc -l <"$out/owner.jsonl")" = 32
for fault in hello marker cleanup reply exit; do
  case "$fault" in
    hello) reason='"id": expected' ;;
    marker) reason='missing owner booked marker' ;;
    cleanup) reason='unexpected owner cleanup' ;;
    reply|exit) reason='unexpected owner exit or reply' ;;
  esac
  status=0
  OWNER_FAULT=$fault timeout 15 ./hekate-owner-scope ./owner-fault >"$out/owner-$fault.out" 2>"$out/owner-$fault.err" || status=$?
  [[ $status == 1 && ! -s "$out/owner-$fault.out" ]]
  grep -Fq "$reason" "$out/owner-$fault.err"
done
stack --stack-yaml "$owner_results_plan" --system-ghc --no-install-ghc --lock-file error-on-write \
  run hekate-owner-results -- "$out/owner.jsonl"
sed 's/^/owner-scope /' "$out/owner.jsonl"
echo "PASS regression owner scope 32"
for probe in Decisions Overlap; do
  for opt in 0 1; do
    ghc "${args[@]}" -rtsopts -O"$opt" -outputdir "$probe-$opt-obj" "$probe.hs" -o "$probe-$opt"
    for n in 1 4; do
      timeout 60 "./$probe-$opt" +RTS -N"$n" >"$out/$probe-$opt-$n.log"
      cmp "$out/$probe-0-1.log" "$out/$probe-$opt-$n.log"
    done
  done
  if [[ $probe == Decisions ]]; then
    trace="$out/$probe-0-1.log"
    ./hekate-callback-results "$trace"
    for fault in missing duplicate outcome; do
      case "$fault" in
        missing) edit='1d'; reason='missing callback row' ;;
        duplicate) edit='1p'; reason='duplicate callback row' ;;
        outcome) edit='s/BeforeSend,Success,"success"/BeforeSend,Success,"raised"/'; reason='unexpected callback success' ;;
      esac
      fixture="$out/callback-$fault.log"
      sed "$edit" "$trace" >"$fixture"
      status=0
      ./hekate-callback-results "$fixture" 2>"$fixture.err" || status=$?
      [[ $status == 1 ]]
      grep -Fq "$reason" "$fixture.err"
    done
  else
    test "$(wc -l < "$out/$probe-0-1.log")" = 16
  fi
  sed "s/^/$probe /" "$out/$probe-0-1.log"
  echo "PASS regression $probe"
done
for probe in Entity Repair ResponseBoundary Head ReplyScope CleanupBoundary; do
  for opt in 0 1; do
    ghc "${args[@]}" -O"$opt" -rtsopts -outputdir "$probe-$opt-obj" "$probe.hs" -o "$probe-$opt"
    for n in 1 4; do
      timeout 35 "./$probe-$opt" +RTS -N"$n" >"$out/$probe-$opt-$n.log"
      cmp "$out/$probe-0-1.log" "$out/$probe-$opt-$n.log"
    done
  done
  count=18
  if [[ $probe == Repair ]]; then count=5; fi
  if [[ $probe == ResponseBoundary ]]; then count=26; fi
  if [[ $probe == Head ]]; then count=22; fi
  if [[ $probe == ReplyScope ]]; then
    count=23
    grep -Fxq '(JoinLate,Complete,[1],[1,0],[77],Clean)' "$out/$probe-0-1.log"
  fi
  if [[ $probe == CleanupBoundary ]]; then count=70; fi
  test "$(wc -l < "$out/$probe-0-1.log")" = "$count"
  sed "s/^/$probe /" "$out/$probe-0-1.log"
  echo "PASS regression $probe $count"
done
cd probes
ghc "${args[@]}" -outputdir tests OperationLifecycle.hs -o tests-bin
timeout 35 ./tests-bin +RTS -N2
for a in ApprovalBinding Handoff OwnerHandoff WorkRetention Once; do
  ghc "${args[@]}" -outputdir "$a-obj" "$a.hs" -o "$a-bin"
  timeout 35 "./$a-bin" +RTS -N2
done
for test in Callbacks Diagnostics; do
  ghc "${args[@]}" -outputdir "$test-obj" "$test.hs" -o "$test-bin"
  for n in 1 4; do
    timeout 60 "./$test-bin" +RTS -N"$n" >"$out/$test-$n.log"
  done
  cmp "$out/$test-1.log" "$out/$test-4.log"
  sed "s/^/$test /" "$out/$test-1.log"
  echo "PASS regression $test"
done
ghc -v0 -XGHC2021 -Wall -Werror HeapDelta.hs -e \
  'if map (liveDelta 10) [9, 10, 11] == [-1, 0, 1] then putStrLn "PASS signed heap deltas" else fail "invalid heap delta"'
for opt in 0 1; do
  ghc "${args[@]}" -O"$opt" -outputdir "history$opt" -rtsopts HistoryHeap.hs -o histories
  for rev in July November; do
    for via in stdio HTTP; do
      for kind in schema path; do
        for storage in copy slice; do
          timeout 25 ./histories "$rev" "$via" "$kind" "$storage" +RTS -T -N1 | sed "s/^/history-$opt /"
        done
      done
    done
  done
  echo "PASS regression detached schema histories -O$opt"
  ghc "${args[@]}" -O"$opt" -outputdir "summary$opt" -rtsopts ReviewHeap.hs -o summaries
  ghc "${args[@]}" -O"$opt" -outputdir "child$opt" -rtsopts -main-is ChildHeap ChildHeap.hs ReviewHeap.hs -o children
  for via in stdio HTTP; do
    for source in tool field; do
      for storage in copy slice; do
        for rev in November July; do
          for kind in choice declaration; do
            timeout 25 ./summaries "$rev" "$via" "$kind" "$source" "$storage" +RTS -T -N1 | sed "s/^/offer-$opt /"
          done
        done
        for mode in remote local; do
          timeout 25 ./children "$mode" "$via" "$source" "$storage" +RTS -T -N1 | sed "s/^/child-$opt /"
        done
      done
    done
  done
  echo "PASS regression detached successful reviews -O$opt"
  ghc "${args[@]}" -O"$opt" -outputdir "worker$opt" -rtsopts WorkerHeap.hs -o workers
  for kind in lazy strict terminal choice watch snapshot history used; do
    timeout 25 ./workers "$kind" +RTS -T -N1 | sed "s/^/worker-heap-$opt /"
  done
  echo "PASS worker retention -O$opt"
  ghc "${args[@]}" -O"$opt" -outputdir "heap$opt" -rtsopts Retain.hs -o retained
  for kind in review followup epoch choice watch; do
    timeout 25 ./retained "$kind" +RTS -T -N1
  done
  echo "PASS detached public values -O$opt"
done
for m in Client.Engine Contract Client.Attempt Client.Stdio Server.Stdio Server.Engine; do
  printf 'module Private where\nimport Hekate.%s\n' "$m" > Private.hs
  diag="$out/hidden-$m.log"
  rc=0
  ghc "${args[@]}" -fno-code Private.hs > "$diag" 2>&1 || rc=$?
  test "$rc" = 1
  grep -Fq "Hekate.$m" "$diag"
  grep -q 'hidden module' "$diag" || { cat "$diag"; exit 1; }
  echo "PASS hidden Hekate.$m"
done
reject() {
  local diag="$out/reject-${3// /-}.log" rc=0
  printf 'module Invalid where\nimport Hekate.Client\n%s\n' "$1" > Invalid.hs
  ghc "${args[@]}" -fno-code Invalid.hs > "$diag" 2>&1 || rc=$?
  test "$rc" = 1
  grep -Ei "$2" "$diag" >/dev/null || { cat "$diag"; exit 1; }
  echo "PASS rejected $3"
}
# Successful neighbours use the same installed units and public operations.
cat > Neighbours.hs <<'HS'
module Neighbours where
import Hekate.Client
import Hekate.Shared
import qualified Hekate.Server as S
import qualified Data.Text

claim :: Interaction s Int -> IO (Snapshot Int)
claim = snapshot
run :: Work s -> IO Execution
run = execute
scoped :: Settings -> Connection -> Request Int -> IO (Either Cause (Watch Int),Cleanup)
scoped cfg link req = withClient cfg link (\c -> withInteraction c 3000 req watch)
synchronous :: Definition () () -> IO (Either Data.Text.Text S.Service)
synchronous def = S.publish November2025 Stdio 0 def Nothing (\() -> pure (S.Return ()))
HS
ghc "${args[@]}" -fno-code Neighbours.hs
reject 'claim :: Work s -> IO (Snapshot Int)
claim job = snapshot job' 'match.*type' 'worker as owner'
reject 'claim = resume' 'not in scope.*resume' 'implicit continuation'
reject 'escape cfg link req = withClient cfg link (\c -> withInteraction c 3000 req pure)' 'escape its scope|match type' 'escaped interaction'

reject 'import Hekate.Shared
import qualified Hekate.Server as H
bad def = H.publish November2025 Stdio 0 def Nothing (\() -> pure (H.AskAgain undefined))' 'match.*type' 'interactive response in synchronous handler'
