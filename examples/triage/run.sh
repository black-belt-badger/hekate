#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
export PYTHONDONTWRITEBYTECODE=1
c=(cabal)
if [[ -n ${MCP_DEMO_STORE:-} ]]; then c+=("--store-dir=$MCP_DEMO_STORE"); fi
"${c[@]}" build --offline -v0 exe:triage
exe=$("${c[@]}" list-bin -v0 exe:triage)
exec "$exe" "$@"
