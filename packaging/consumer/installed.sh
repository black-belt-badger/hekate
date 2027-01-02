#!/usr/bin/env bash
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
unset PYTHONOPTIMIZE
out=$(realpath -m -- "${1:?supply a fresh output directory under existing package evidence}")
cd -P "$(dirname "$0")/../.."
case "$out/" in "$PWD/"*) echo "choose an external directory" >&2; exit 2;; esac
scratch=$(realpath -e -- "${TMPDIR:-/tmp}")
case "$scratch/" in "$PWD/"*) echo "choose an external TMPDIR" >&2; exit 2;; esac
mkdir -- "$out"
echo "Installed evidence in $out"
tmp=$(mktemp -d --tmpdir="$scratch")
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
packaging/haskell/install-consumer-drivers "$tmp" conversations booking callback-results cancel-metadata readiness owner-scope installed
owner_results_plan="$PWD/packaging/haskell/owner-results/stack.yaml"
# Use only the registered Hekate units named by the verified archive plan.
packaging/haskell/projects --installed-unit-ids "$tmp/joint" "$out/joint-plan.json" > "$out/joint-unit-ids.txt"
mapfile -t units < "$out/joint-unit-ids.txt"
args=(-v0 -XGHC2021 -Wall -Werror -hide-all-packages -package-db "$store" -package-db "$db"
  -package base -package text -package deepseq -package aeson -package bytestring -threaded)
for unit in "${units[@]}"; do args+=(-package-id "$unit"); done
printf '%s\n' "${args[@]}" > "$tmp/ghc-args"
export HEKATE_INSTALLED_OUT="$out" HEKATE_INSTALLED_GHC_ARGS="$tmp/ghc-args"
export HEKATE_INSTALLED_OWNER_RESULTS_PLAN="$owner_results_plan"
cd "$tmp"
./hekate-installed
