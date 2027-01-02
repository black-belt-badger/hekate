#!/usr/bin/env bash
set -euo pipefail
if (( $# != 4 )); then
  echo "usage: bash $0 CHECKOUT HASKELL_EVIDENCE PYTHON_WITNESSES PYTHON_LOG" >&2
  exit 2
fi
root=$1
haskell=$2
reference=$3/executions.jsonl
legacy=$4

mapfile -t rows < <(awk -F '\t' '$1 == "test/mutations/mutate-generation-progress.py" {
  printf "%02d\t%s\t%s\n", $2, $3, $4
}' "$root/tools/verification/mutations.tsv")
(( ${#rows[@]} == 3 ))
jq -es 'length == 4' "$reference" > /dev/null

compare_case() {
  local ix=$1 id=$2 inventory_label=$3
  local trial="$haskell/$id"
  local edit_path= before= after=
  if (( ix > 0 )); then
    read -r edit_path < "$trial/edit.path"
    read -r before _ < <(sha256sum -- "$trial/edit.before")
    read -r after _ < <(sha256sum -- "$trial/edit.after")
  fi
  printf '%s\t' "$id"
  jq -es --arg path "$edit_path" --arg before "$before" --arg after "$after" \
    --argjson ix "$ix" --arg id "$id" --arg inventory "$inventory_label" \
    --slurpfile result "$trial/result.json" --rawfile compiled "$trial/compiled" \
    --rawfile stderr "$trial/detector.stderr" --rawfile legacy "$legacy" '
    .[$ix] as $py | $result[0] as $hs
    | $hs.case == $id
      and $hs.command == ["bash", "test/integration/source.sh", "--generation-progress-only"]
      and $py.command == $hs.command and $py.exit == $hs.exit
      and ($py.compile | length == 1 and (.[0] | startswith("compiled ")
          and contains(" test/integration/source/GenerationProgress.hs ")))
      and ($compiled | startswith("compiled ")
          and contains(" test/integration/source/GenerationProgress.hs "))
      and (if $ix == 0 then
             $hs.result == "Passed" and $hs.exit == 0 and ($py.edits == {})
           else
             $hs.result == "Detected" and $hs.exit == 1 and $py.edits == {($path): [$before, $after]}
             and ($hs.label + " " + ($hs.witness | ltrimstr("ten: "))) == $inventory
             and ($legacy | split("\n") | index("DETECTED " + $inventory) != null)
             and ($py.stderr | split("\n") | index($hs.witness) != null)
             and ($stderr | split("\n") | index($hs.witness) != null)
           end)
  ' "$reference"
}
compare_case 0 control ""
for index in 1 2 3; do
  IFS=$'\t' read -r id description log <<< "${rows[index - 1]}"
  [[ $id == "0$index" && $log == "mutate-generation-progress/$id.log" ]]
  compare_case "$index" "$id" "$description"
done
printf 'PASS control and three generation-progress cases\n'
