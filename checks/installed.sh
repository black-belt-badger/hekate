#!/usr/bin/env bash
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
unset PYTHONOPTIMIZE
out=$(realpath -m "${1:-$(mktemp -d)/installed}")
cd "$(dirname "$0")/.."
case "$out/" in "$PWD/"*) echo "choose an external directory" >&2; exit 2;; esac
mkdir -- "$out"
echo "Installed evidence in $out"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
c=(cabal)
if [[ -n ${MCP_DEMO_STORE:-} ]]; then c+=("--store-dir=$MCP_DEMO_STORE"); fi
"${c[@]}" sdist --output-directory="$tmp/pkg" --builddir="$tmp/sdist"
mkdir "$tmp/tree"
tar -xzf "$tmp"/pkg/*.tar.gz --strip-components=1 -C "$tmp/tree"
for f in *.md *.sh LICENSE cabal.project *.cabal examples src checks formal scripts package.yaml stack.yaml stack.yaml.lock test; do
  diff -qr --exclude=__pycache__ "$f" "$tmp/tree/$f"
done
echo 'PASS source distribution matches complete experiment'
cd "$tmp/tree"
"${c[@]}" build --offline --builddir="$tmp/build" lib:hekate
store=$("${c[@]}" path --output-format=json | python3 -c 'import json,sys; print(json.load(sys.stdin)["compiler"]["store-path"]+"/package.db")')
db="$tmp/build/packagedb/ghc-$(ghc --numeric-version)"
mkdir "$tmp"/{buyer-src,seller-src,probes}
cp examples/{Buyer,Checkout}.hs "$tmp/buyer-src"
cp examples/{Seller,SellerPolicy}.hs "$tmp/seller-src"
cp examples/{Checkout,SellerPolicy}.hs checks/{Eleven,Retain,WorkerHeap,Twelve,Once,Thirteen,Handoff,Fourteen,Callbacks,HistoryHeap,Diagnostics,ReviewHeap,ChildHeap}.hs "$tmp/probes"
cp checks/{Overlap.hs,Decisions.hs,Head.hs,CleanupBoundary.hs,ReplyScope.hs,ResponseBoundary.hs,Entity.hs,Repair.hs,OwnerScope.hs,owner_scope.py,conversations.py,readiness.py,cancel_metadata.py,booking.py,Booking.hs,ReadyHost.hs,CancelHost.hs} "$tmp"
cd "$tmp"
args=(-v0 -XGHC2021 -Wall -Werror -hide-all-packages -package-db "$store" -package-db "$db"
  -package hekate -package base -package text -package deepseq -package aeson -package bytestring -threaded)
(cd buyer-src; ghc "${args[@]}" Buyer.hs -o ../buyer)
(cd seller-src; ghc "${args[@]}" Seller.hs -o ../seller)
timeout 45 python3 -u conversations.py
for pair in ReadyHost:readiness CancelHost:cancel_metadata Booking:booking; do
  host=${pair%:*}; probe=${pair#*:}
  ghc "${args[@]}" -rtsopts -outputdir "$host-obj" "$host.hs" -o "$host"
  for n in 1 4; do
    trace="$out/$probe-$n.jsonl"
    timeout 60 python3 -u "$probe.py" "./$host" "$n" >"$trace"
    case "$host" in ReadyHost) count=30;; CancelHost) count=36;; Booking) count=26;; esac
    test "$(wc -l <"$trace")" = "$count"
    sed "s/^/$probe-$n /" "$trace"
  done
  if [[ $host != ReadyHost ]]; then cmp "$out/$probe-1.jsonl" "$out/$probe-4.jsonl"; fi
  if [[ $host == Booking ]]; then echo "PASS v14.7 $probe"; else echo "PASS v14.6 $probe"; fi
done
ghc "${args[@]}" -rtsopts -outputdir owner-obj OwnerScope.hs -o owner
timeout 90 python3 -Bu owner_scope.py ./owner >"$out/owner.jsonl"
test "$(wc -l <"$out/owner.jsonl")" = 32
sed 's/^/owner-scope /' "$out/owner.jsonl"
echo "PASS v14.8 owner scope 32"
for probe in Decisions Overlap; do
  for opt in 0 1; do
    ghc -v0 -XGHC2021 -package-db "$store" -package-db "$db" -package hekate -threaded -rtsopts -O"$opt" -outputdir "$probe-$opt-obj" "$probe.hs" -o "$probe-$opt"
    for n in 1 4; do
      timeout 60 "./$probe-$opt" +RTS -N"$n" >"$out/$probe-$opt-$n.log"
      cmp "$out/$probe-0-1.log" "$out/$probe-$opt-$n.log"
    done
  done
  if [[ $probe == Decisions ]]; then
    python3 -Bu tree/checks/callback_results.py "$out/$probe-0-1.log"
  else
    test "$(wc -l < "$out/$probe-0-1.log")" = 16
  fi
  sed "s/^/$probe /" "$out/$probe-0-1.log"
  echo "PASS v14.12 $probe"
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
  if [[ $probe == CleanupBoundary ]]; then echo "PASS v14.11 $probe $count"
  elif [[ $probe == Head || $probe == ReplyScope ]]; then echo "PASS v14.10 $probe $count"
  elif [[ $probe == ResponseBoundary ]]; then echo "PASS v14.9 $probe $count"
  else echo "PASS v14.8 $probe $count"; fi
done
cd probes
ghc "${args[@]}" -outputdir tests Eleven.hs -o tests-bin
timeout 35 ./tests-bin +RTS -N2
for a in Fourteen Handoff Thirteen Twelve Once; do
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
  echo "PASS v14.2 $test"
done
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
  echo "PASS v14.2 detached schema histories -O$opt"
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
  echo "PASS v14.3 detached successful reviews -O$opt"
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
for m in Client Contract Attempt Stdio Server; do
  printf 'module Private where\nimport Hekate.%s\n' "$m" > Private.hs
  diag="$out/hidden-$m.log"
  if ghc "${args[@]}" -fno-code Private.hs > "$diag" 2>&1; then exit 1; fi
  grep -q 'hidden module' "$diag" || { cat "$diag"; exit 1; }
  echo "PASS hidden Hekate.$m"
done
reject() {
  local diag="$out/reject-${3// /-}.log"
  printf 'module Invalid where\nimport Hekate\n%s\n' "$1" > Invalid.hs
  if ghc "${args[@]}" -fno-code Invalid.hs > "$diag" 2>&1; then exit 1; fi
  grep -Ei "$2" "$diag" >/dev/null || { cat "$diag"; exit 1; }
  echo "PASS rejected $3"
}
reject 'claim :: Work s -> IO (Snapshot Int)
claim job = snapshot job' 'match.*type' 'worker as owner'
reject 'claim = resume' 'not in scope' 'implicit continuation'
reject 'escape cfg link req = withClient cfg link (\c -> withInteraction c 3000 req pure)' 'escape its scope|match type' 'escaped interaction'

reject 'import qualified Hekate.Host as H
bad def = H.publish November2025 Stdio 0 def Nothing (\() -> pure (H.AskAgain undefined))' 'match.*type' 'interactive response in synchronous handler'
