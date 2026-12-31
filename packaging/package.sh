#!/usr/bin/env bash
# The imported archive is immutable. Every consumer gets private extracts.
set -euo pipefail
tag=$(realpath -e -- "$1")
work=$(realpath -m -- "$2")
out=$(realpath -e -- "$3")
export BUILD_JOBS=${BUILD_JOBS:-2}
mkdir "$work" "$out/pkg"
cabal sdist hekate-shared hekate-client hekate-server triage --output-directory="$out/pkg" --builddir="$work/sdist"
(cd "$out/pkg"; sha256sum *.tar.gz | tee "$out/archives.sha256")
HEKATE_SOURCE="$PWD" HEKATE_RECORD="$out" stack --stack-yaml packaging/haskell/stack.yaml \
  --system-ghc --no-install-ghc --lock-file error-on-write -j"$BUILD_JOBS" test hekate-packaging-tests:exe:hekate-unpack hekate-packaging-tests:test:archive-spec hekate-api-map:test:api-map-spec
stack --stack-yaml packaging/haskell/owner-results/stack.yaml --system-ghc --no-install-ghc \
  --lock-file error-on-write -j"$BUILD_JOBS" test hekate-owner-results
plan=(stack --stack-yaml packaging/haskell/stack.yaml --system-ghc --no-install-ghc --lock-file error-on-write)
"${plan[@]}" -j"$BUILD_JOBS" build haddock-bundles
markdown=$("${plan[@]}" path --snapshot-install-root)/bin/haddock-bundles
for name in hekate-shared hekate-client hekate-server triage; do
  tree="$work/check-$name"
  packaging/haskell/unpack "$out" "$name" "$tree" > "$out/$name.inventory.json"
  cmp "$tag/LICENSE" "$tree/LICENSE"
  grep -Fq BSD-3-Clause "$tree/$name.cabal"
  test -f "$tree/README.md"
  "$markdown" check-markdown "$tree"
  (cd "$tree"; cabal check)
done
packaging/haskell/projects "$out" "$work" "$out" shared client server triage joint
HEKATE_JOINT_ROOT="$work/joint" HEKATE_JOINT_PLAN="$out/joint-plan.json" \
  "${plan[@]}" -j"$BUILD_JOBS" test hekate-packaging-tests:test:project-spec
(cd "$tag"; cabal build --offline -j"$BUILD_JOBS" --builddir="$work/import" lib:mcp-fourteen)
store=$(cabal path --output-format=json | python3 -c 'import json,sys; print(json.load(sys.stdin)["compiler"]["store-path"]+"/package.db")')
packaging/haskell/install-consumer-drivers "$work" conversations api-map
"$work/hekate-api-map" "$tag" "$work" "$store" "$out"
# Keep the real seller's protocol output and substitute an incorrect effect count.
cat > "$work/purchase/wrong-effects" <<'PEER'
#!/usr/bin/env bash
set -eu
./seller "$@" 2>/dev/null
echo 'effects 9' >&2
PEER
chmod +x "$work/purchase/wrong-effects"
rc=0
(cd "$work/purchase"; timeout 45 ../hekate-conversations ./buyer ./wrong-effects) >"$out/wrong-effects.log" 2>&1 || rc=$?
test "$rc" = 1
grep -Fq 'unexpected seller effects' "$out/wrong-effects.log"
frame_checks="$PWD/packaging/consumer/check-conversation-frames.sh"
(cd "$work/purchase"; bash "$frame_checks" "$out")
python3 packaging/quickstart.py "$work" "$out"
