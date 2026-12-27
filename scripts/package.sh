#!/usr/bin/env bash
# The source parameter is the immutable import archive. Everything else is external.
set -euo pipefail
tag=$1 work=$2 out=$3
mkdir "$work" "$out/pkg"
(cd triage; cabal sdist all --output-directory="$out/pkg" --builddir="$work/sdist")
(cd "$out/pkg"; sha256sum *.tar.gz | tee "$out/archives.sha256")
mkdir "$work/tree" "$work/triage"
tar -xzf "$out/pkg/hekate-0.1.0.0.tar.gz" --strip-components=1 -C "$work/tree"
tar -xzf "$out/pkg/triage-0.2.0.14.tar.gz" --strip-components=1 -C "$work/triage"
python3 scripts/doclinks.py "$work/tree" "$work/triage"
mv "$work/triage" "$work/tree/triage"
# Keep documentation navigation intact for consumers of the source archive.
for dir in docs .agents; do
  diff -qr "$dir" "$work/tree/$dir"
done
for dir in . triage; do
  cmp "$tag/LICENSE" "$work/tree/$dir/LICENSE"
  cmp "$dir/package.yaml" "$work/tree/$dir/package.yaml"
  (cd "$work/tree/$dir"; grep -E '^license: +BSD-3-Clause$' ./*.cabal; cabal check)
done
(cd "$tag"; cabal build --offline --builddir="$work/import" lib:mcp-fourteen)
(
  cd "$work/tree/triage"
  cabal build --offline --builddir="$work/candidate" exe:triage
  exe=$(cabal list-bin --offline --builddir="$work/candidate" -v0 exe:triage)
  python3 peer.py add "$work/work.db" T-7 'Review the Łódź timetable'
  for date in 2025-11-25 2026-07-28; do
    timeout 20 "$exe" "$date" stdio "$work/work.db" show T-7 | tee "$out/stdio-$date.jsonl"
  done
)
cp "$work/candidate/cache/plan.json" "$out/consumer-plan.json"
python3 - "$out" <<'PY'
from pathlib import Path
import sys, json
out = Path(sys.argv[1])
packages = {p["pkg-name"] for p in json.loads((out/"consumer-plan.json").read_text())["install-plan"]}
assert {"hekate", "triage"} <= packages
assert not packages.intersection({"mcp-fourteen", "mcp-client", "mcp-server", "mcp-protocol"})
for date in ("2025-11-25", "2026-07-28"):
    events = list(map(json.loads, (out/f"stdio-{date}.jsonl").read_text().splitlines()))
    row = dict(ticket="T-7", title="Review the Łódź timetable", version=1, assignee="", operation="")
    assert events[-2:] == [dict(outcome="inspected", details=dict(row=row)), dict(cleanup="Clean")], events
PY
store=$(cabal path --output-format=json | python3 -c 'import json,sys; print(json.load(sys.stdin)["compiler"]["store-path"]+"/package.db")')
python3 scripts/api.py "$tag" "$work" "$store" "$out"

# Use the literal README snippets, with no checkout in the import path.
mkdir "$work/consumer"
export HEKATE="$work/tree"
cd "$work/consumer"
python3 - "$HEKATE/README.md" <<'PY'
from pathlib import Path
import re, sys
quick = Path(sys.argv[1]).read_text().split("## First call through Triage")[0]
for language, path in [("haskell","Call.hs"), ("bash","install.sh")]:
    block, = re.findall(r"^```" + language + r"\n(.*?)^```$", quick, re.M | re.S)
    Path(path).write_text(block)
PY
bash -x install.sh | tee "$out/quick-start.log"
for date in 2025-11-25 2026-07-28; do
  grep -Fxq "(\"$date\",[\"#ff0000\"],ExitSuccess)" "$out/quick-start.log"
  grep -Fxq "PASS $date red twice, tool refusal, -32602, red again, clean EOF" "$out/quick-start.log"
done
