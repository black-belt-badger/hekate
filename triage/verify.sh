#!/usr/bin/env bash
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
unset PYTHONOPTIMIZE
out=$(realpath -m "${1:?supply a fresh output directory}")
cd "$(dirname "$0")"
case "$out/" in "$PWD/"*) echo "choose an external directory" >&2; exit 2;; esac
mkdir -- "$out"
mkdir "$out/pkg"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
mkdir "$tmp/tree" "$tmp/tree/triage"
c=(cabal)
if [[ -n ${MCP_DEMO_STORE:-} ]]; then c+=("--store-dir=$MCP_DEMO_STORE"); fi
ghc --version
cabal --numeric-version
python3 --version
"${c[@]}" sdist --output-directory="$out/pkg" --builddir="$tmp/sdist" all
(cd "$out/pkg" && sha256sum *.tar.gz)
tar -xzf "$out/pkg/hekate-0.1.0.0.tar.gz" --strip-components=1 -C "$tmp/tree"
tar -xzf "$out/pkg/triage-0.2.0.14.tar.gz" --strip-components=1 -C "$tmp/tree/triage"
for file in app *.hs *.py *.md *.sh *.cabal cabal.project LICENSE package.yaml; do
  diff -qr "$file" "$tmp/tree/triage/$file"
done
for file in ../src ../checks ../formal ../examples ../*.md ../*.cabal ../LICENSE ../*.sh ../cabal.project ../test ../scripts ../package.yaml ../stack.yaml ../stack.yaml.lock; do
  diff -qr --exclude=__pycache__ "$file" "$tmp/tree/${file##*/}"
done
cd "$tmp/tree/triage"
"${c[@]}" build --offline --builddir="$tmp/build" exe:triage
exe=$("${c[@]}" list-bin --builddir="$tmp/build" -v0 exe:triage)
db="$tmp/build/packagedb/ghc-$(ghc --numeric-version)"
ghc-pkg --package-db="$db" field hekate exposed-modules
timeout 40 python3 negotiation.py > "$out/negotiation.jsonl"
timeout 360 python3 exercise.py "$exe" "$out/traces" > "$out/results.jsonl"
python3 - "$out" <<'PY'
import collections
import json
import sys
from pathlib import Path
out = Path(sys.argv[1])
probes = list(map(json.loads, (out / "negotiation.jsonl").read_text().splitlines()))
assert len(probes) == len({(p["date"], p["via"], p["case"]) for p in probes}) == 33
assert collections.Counter((p["date"], p["via"]) for p in probes) == {
    ("2025-11-25","stdio"):7, ("2025-11-25","http"):7,
    ("2026-07-28","stdio"):9, ("2026-07-28","http"):10}
print("Verified 33 negotiation probes.")
rows = list(map(json.loads, (out / "results.jsonl").read_text().splitlines()))
counts = collections.Counter((r["date"],r["transport"]) for r in rows)
assert counts == {("2025-11-25","stdio"):31, ("2025-11-25","http"):32,
                  ("2026-07-28","stdio"):36, ("2026-07-28","http"):38}, counts
assert len({(r["date"],r["transport"],r["case"]) for r in rows}) == len(rows) == 137
assert len(list((out/"traces").glob("*.json"))) == len(rows)
for group, n in sorted(counts.items()):
    print(*group, n, "cases")
print(f"Verified {len(rows)} workflows including declaration drift, cancellation and reconciliation.")
PY

timeout 120 python3 receipt.py "$PWD" "$exe" "$out/receipts" >"$out/receipts.jsonl"
timeout 120 python3 probe.py "$PWD" "$exe" "$out/controls" >"$out/controls.jsonl"
timeout 45 python3 restart.py "$exe" >"$out/restart.jsonl"
timeout 45 python3 wire.py >"$out/wire.jsonl"
python3 - "$out" <<'PY'
import json, sys
from pathlib import Path
for name,count in (("receipts",24),("controls",42),("restart",2),("wire",38)):
    rows=list(map(json.loads,(Path(sys.argv[1])/(name+".jsonl")).read_text().splitlines()))
    keys={(r["date"],r["via"],r["case"]) if name!="restart" else r["profile"] for r in rows}
    assert len(rows)==len(keys)==count,(name,len(rows),len(keys))
    print("PASS regression",name,count)
PY

timeout 90 python3 admission.py >"$out/admission.jsonl"
timeout 270 python3 roundtrip.py "$exe" >"$out/roundtrip.jsonl"
python3 - "$out" <<'CASES'
from pathlib import Path
from collections import Counter
import json, sys
for name,nov,jul in (("admission",38,39),("roundtrip",9,9)):
    rows=list(map(json.loads,(Path(sys.argv[1])/(name+".jsonl")).read_text().splitlines()))
    assert len(rows)==len({(r["date"],r["via"],r["case"]) for r in rows})
    assert Counter((r["date"],r["via"]) for r in rows)=={
        (date,via):count for date,count in (("2025-11-25",nov),("2026-07-28",jul)) for via in ("stdio","http")}
    print("PASS regression",name,len(rows))
CASES

timeout 45 python3 ../checks/metadata.py --queue >"$out/metadata.jsonl"
timeout 270 python3 lookup.py "$exe" >"$out/lookup.jsonl"
python3 - "$out" <<'CASES'
from pathlib import Path
import json, sys
for name in ("metadata", "lookup"):
    rows = list(map(json.loads, (Path(sys.argv[1])/(name+".jsonl")).read_text().splitlines()))
    assert len(rows) == len({(r["date"],r["via"],r["case"]) for r in rows}) == 56
    if name == "metadata":
        assert sum(r["rejected"] for r in rows) == 30 and all(r["committed"] for r in rows)
    else:
        assert sum(r["committed"] for r in rows) == 32
        assert sum(r["legacyOfferRetained"] for r in rows) == 12
        assert all(r["reads"] == (["inspected","assignment-found","verified"]*2 if r["committed"] else []) for r in rows)
    print("PASS regression", name, len(rows))
CASES

timeout 60 python3 ../checks/edges.py --queue >"$out/edges.jsonl"
timeout 120 python3 lookup.py "$exe" --joint >"$out/joint.jsonl"
timeout 380 python3 -u limits.py "$exe" >"$out/limits.jsonl"
python3 - "$out" <<'CASES'
from pathlib import Path
import json, sys
for name, count in (("edges",46), ("joint",12), ("limits",43)):
    rows = list(map(json.loads, (Path(sys.argv[1])/(name+".jsonl")).read_text().splitlines()))
    assert len(rows) == len({(r["date"],r["via"],r["case"],r.get("literal")) for r in rows}) == count
    if name == "joint":
        assert sum(r["committed"] for r in rows) == 4 and sum(len(r["reads"]) for r in rows) == 24
        assert sum(r["legacyOfferRetained"] for r in rows) == 4
    if name == "limits":
        assert sum(r.get("verified", False) for r in rows) == 19
        assert sum(r.get("read", False) for r in rows) == 4
    print("PASS regression", name, count)
CASES

timeout 60 python3 -u repeated.py >"$out/repeated.jsonl"
timeout 200 python3 -u refusals.py "$exe" >"$out/refusals.jsonl"
python3 - "$out" <<'CASES'
from pathlib import Path
import json, sys
out = Path(sys.argv[1])
repeated = list(map(json.loads, (out/"repeated.jsonl").read_text().splitlines()))
assert len(repeated) == len({(r["phase"],r["case"]) for r in repeated}) == 50
assert sum((r["status"],r["code"]) == (400,-32020) for r in repeated) == 45
print("PASS regression repeated headers 50")
refusals = list(map(json.loads, (out/"refusals.jsonl").read_text().splitlines()))
assert len(refusals) == len({(r["date"],r["via"],r["case"]) for r in refusals}) == 20
assert all(len(set(r["terminal"])) == 2 for r in refusals)
print("PASS regression terminal refusals 20")
CASES

timeout 45 python3 -Bu ../checks/fields.py --queue >"$out/fields.jsonl"
test "$(wc -l < "$out/fields.jsonl")" = 32
echo "PASS regression HTTP fields 32"
timeout 70 python3 -Bu relay.py "$PWD" "$exe" >"$out/relay.jsonl"
test "$(wc -l < "$out/relay.jsonl")" = 6
echo "PASS regression approved writes 6"
timeout 45 python3 -Bu ../checks/http_fields.py --queue > "$out/http-fields.jsonl"
test "$(wc -l < "$out/http-fields.jsonl")" = 23
echo "PASS regression July mirrored header values 23"
timeout 100 python3 -Bu padding.py "$PWD" "$exe" > "$out/padding.jsonl"
test "$(wc -l < "$out/padding.jsonl")" = 7
echo "PASS regression July claim and November receipt reads 7"

store=$("${c[@]}" path --output-format=json | python3 -c 'import json,sys; print(json.load(sys.stdin)["compiler"]["store-path"]+"/package.db")')
for opt in 0 1; do
  ghc -XGHC2021 -XOverloadedStrings -Wall -Werror -O"$opt" -v0 -threaded -rtsopts \
    -hide-all-packages -package-db "$store" -package-db "$db" -package hekate \
    -package base -package text -package bytestring -package aeson -package deepseq \
    -iapp -outputdir "$tmp/pair-$opt" PairScope.hs -o "$tmp/pair"
  for n in 1 4; do
    timeout 30 "$tmp/pair" +RTS -N"$n" >"$out/pair-$opt-$n.log"
    cmp "$out/pair-0-1.log" "$out/pair-$opt-$n.log"
  done
done
test "$(wc -l < "$out/pair-0-1.log")" = 12
echo "PASS regression paired join 12"
timeout 120 python3 -Bu expiry.py "$PWD" "$exe" >"$out/expiry.jsonl"
test "$(wc -l < "$out/expiry.jsonl")" = 13
echo "PASS regression paired HTTP reads 13"
timeout 90 python3 -Bu lifetime.py "$exe" >"$out/lifetime.jsonl"
test "$(wc -l < "$out/lifetime.jsonl")" = 27
echo "PASS regression HTTP methods and lifetime 27"
timeout 90 python3 -Bu retirement.py "$PWD" "$exe" >"$out/retirement.jsonl"
test "$(wc -l < "$out/retirement.jsonl")" = 16
echo "PASS regression retirement and readiness 16"
timeout 150 python3 -Bu diagnostics.py "$PWD" "$exe" >"$out/diagnostics.jsonl"
test "$(wc -l <"$out/diagnostics.jsonl")" = 20
echo "PASS regression paired reads and refusal diagnostics 20"

timeout 150 python3 -Bu arguments.py "$PWD" "$exe" >"$out/arguments.jsonl"
test "$(wc -l < "$out/arguments.jsonl")" = 8
python3 -Bu offer_clock.py "$PWD" >"$out/offer-clock.jsonl"
test "$(wc -l < "$out/offer-clock.jsonl")" = 12
echo "PASS regression argument and expiry checks"
python3 -Bu ../checks/versions.py --queue "$PWD" >"$out/versions.jsonl"
test "$(wc -l < "$out/versions.jsonl")" = 10
echo "PASS regression Triage HTTP versions"
