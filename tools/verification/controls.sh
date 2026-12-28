#!/usr/bin/env bash
# Keep all edits and Hpack rewrites in the disposable copy.
set -euo pipefail
cp -R "$1" "$2"
checkout=$PWD
cd "$2"
out=$3
python3 -u tools/verification/runner_controls.py "$out/runner-controls" "$checkout"
stack_test=(stack --no-terminal --system-ghc --no-install-ghc -j"$BUILD_JOBS" test hekate-tests)
expect_failure() {
  local log=$1 message=$2
  shift 2
  local rc=0
  "${stack_test[@]}" "$@" > "$out/$log.log" 2>&1 || rc=$?
  cat "$out/$log.log"
  test "$rc" = 1
  grep -Fq "$message" "$out/$log.log"
  grep -Fq '1 failure' "$out/$log.log"
}

cat >test/spec/UnregisteredSpec.hs <<'HS'
module UnregisteredSpec (spec) where
import Test.Hspec
spec :: Spec
spec = it "discovers an unregistered module" (expectationFailure "discovery tripwire")
HS
expect_failure discovery 'discovery tripwire'
grep -Fq 'discovers an unregistered module' "$out/discovery.log"
rm test/spec/UnregisteredSpec.hs
"${stack_test[@]}" |& tee "$out/discovery-restored.log"

cp packages/hekate-shared/src/Hekate/Contract.hs original
sed -i 's/^limit = 9007199254740991$/limit = 9007199254740992/' packages/hekate-shared/src/Hekate/Contract.hs
diff -u original packages/hekate-shared/src/Hekate/Contract.hs > "$out/off-by-one.diff" || test "$?" = 1
test -s "$out/off-by-one.diff"
"${stack_test[@]}" --no-run-tests
expect_failure neighbour 'input = 9007199254740992'
seed=$(sed -nE 's/.*Randomized with seed ([0-9]+).*/\1/p' "$out/neighbour.log" | head -1)
test -n "$seed"
echo "$seed" > "$out/seed"
expect_failure replay 'input = 9007199254740992' --test-arguments="--seed=$seed"
for trial in neighbour replay; do
  grep -Fq "Randomized with seed $seed" "$out/$trial.log"
  grep -Fq 'rejects both immediate neighbours' "$out/$trial.log"
done
mv original packages/hekate-shared/src/Hekate/Contract.hs
"${stack_test[@]}" --test-arguments="--seed=$seed" |& tee "$out/restored.log"
