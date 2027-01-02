#!/usr/bin/env bash
# Measurement harness. The Haskell executable itself only needs the standalone
# Quint compiler (through quint-tlc) and the helpers on restricted_path.
set -euo pipefail
if (( $# != 3 )); then
  echo "usage: $0 ABSOLUTE-HEKATE-QUINT ABSOLUTE-NPM-QUINT NEW-EVIDENCE-DIR" >&2
  exit 2
fi
candidate=$(realpath "$1")
npm_quint=$(realpath "$2")
out=$(realpath -m "$3")
cd -P "$(dirname "$0")/../../.."
mkdir -- "$out"
test "$(timeout 30 "$npm_quint" --version)" = 0.35.1
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
restricted_path=$work/bin
mkdir "$restricted_path"
ln -s "$(command -v sha256sum)" "$restricted_path/sha256sum"
# The upstream wrapper calls curl only for an absent cached asset.
if [[ ! -f ${QUINT_TOOLS_DIR:?set QUINT_TOOLS_DIR}/quint-linux-amd64 ]]; then
  ln -s "$(command -v curl)" "$restricted_path/curl"
fi

for src in docs/developer/formal/quint/*.qnt; do
  name=$(basename "$src" .qnt)
  timeout 120 "$npm_quint" typecheck --out "$out/$name.npm.json" "$src" >"$out/$name.npm.log" 2>&1
  { time timeout 240 env PATH="$restricted_path" "$candidate" typecheck "$src" \
      "$out/$name.json" "$out/$name.log"; } >"$out/$name.timing" 2>&1
  cmp "$out/$name.npm.json" "$out/$name.json"
  cmp "$out/$name.npm.log" "$out/$name.log"
  echo "PASS $name raw typed JSON and diagnostics"
done

(
  cd "$work"
  printf '%s\n' 'module Broken { pure val Wrong: bool = 1 }' > Broken.qnt
  npm_status=0
  candidate_status=0
  timeout 120 "$npm_quint" typecheck --out "$out/Broken.npm.json" Broken.qnt \
    >"$out/Broken.npm.log" 2>&1 || npm_status=$?
  timeout 240 env PATH="$restricted_path" "$candidate" typecheck Broken.qnt \
    "$out/Broken.json" "$out/Broken.log" >"$out/Broken.stderr" 2>&1 || candidate_status=$?
  printf 'npm exit=%s; candidate exit=%s\n' "$npm_status" "$candidate_status" >"$out/Broken.status"
  test "$npm_status" -eq 1
  test "$candidate_status" -eq 1
  test ! -e "$out/Broken.json"
  # Quint emits its type error in --out. Its wrapper exposes the source location
  # and explanation rather than returning an invalid typed document.
  explanation=$(jq -er '.errors | select(length == 1) | .[0].explanation' "$out/Broken.npm.json")
  [[ $explanation == "[QNT000] Couldn't unify int and bool"* ]]
  grep -Fq -- "${explanation%%$'\n'*}" "$out/Broken.log"
  grep -Fq -- "Broken.qnt:" "$out/Broken.log"
)
find "$QUINT_TOOLS_DIR" -type f -print0 | sort -z | xargs -0 sha256sum >"$out/compiler-cache.sha256"
test "$(find "$QUINT_TOOLS_DIR" -mindepth 1 -printf '%P\n')" = quint-linux-amd64
echo "PASS expected typecheck failure and standalone-only cache"
