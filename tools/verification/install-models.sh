#!/usr/bin/env bash
set -euo pipefail
cache=$HEKATE_CACHE
bin="$ZEROSHOT_TOOLS/bin"
mkdir -p "$cache" "$bin"
source tools/verification/download.sh

if [[ $(node --version 2>/dev/null || true) != v24.22.3 || $(npm --version 2>/dev/null || true) != 11.19.1 ]]; then
  download https://nodejs.org/dist/v24.22.3/node-v24.22.3-linux-x64.tar.xz "$cache/node.tar.xz" \
    4f2b175a6d53a5c617a80dba2676238a0688cef28c6da4eba35c7d844e66fcfb
  mkdir -p "$bin/hekate-node"
  tar -xJf "$cache/node.tar.xz" --strip-components=1 -C "$bin/hekate-node"
  hash -r
fi
test "$(node --version)" = v24.22.3
test "$(npm --version)" = 11.19.1
mkdir -p "$cache/quint"
cp tools/verification/quint/package{,-lock}.json "$cache/quint/"
npm ci --prefix "$cache/quint" --cache "$cache/npm" --ignore-scripts --no-audit --no-fund
test "$("$QUINT" --version)" = 0.35.1
