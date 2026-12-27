#!/usr/bin/env bash
# Called from the project root. Project caches never depend on sibling trees.
set -euo pipefail
cache=${HEKATE_CACHE:-"$PWD/.hekate"}
bin=${ZEROSHOT_TOOLS:-"$HOME/.local"}/bin
mkdir -p "$cache" "$bin" .hekate
cache=$(realpath "$cache")
export STACK_ROOT="$cache/stack" CABAL_DIR="$cache/cabal" TLA2TOOLS="$cache/tla2tools.jar"
tool_path="$bin/hekate-ghc/bin:$bin/hekate-cabal:$bin/hekate-stack:$bin/hekate-java/bin:$bin"
export PATH="$tool_path:$PATH"
unset CABAL_CONFIG GHC_PACKAGE_PATH STACK_YAML MCP_DEMO_STORE
export GHC_ENVIRONMENT=-
for tool in git curl tar gzip xz make gcc g++ patch sha256sum timeout python3; do
  command -v "$tool" || { echo "Missing $tool (see CONTRIBUTING.md)" >&2; exit 1; }
done
python3 - <<'PY'
import socket, sqlite3, sys, tomllib, yaml
assert sys.version_info >= (3, 11)
print(sys.version, "SQLite", sqlite3.sqlite_version, "PyYAML", yaml.__version__)
with socket.socket() as test:
    test.bind(("127.0.0.1", 0))
    test.listen()
    with socket.create_connection(test.getsockname(), timeout=5):
        test.accept()[0].close()
PY

download() {
  local url=$1 file=$2 digest=$3
  if [[ ! -f $file ]]; then
    curl -fLsS --retry 3 --max-time 300 "$url" -o "$file.part"
    echo "$digest  $file.part" | sha256sum -c -
    mv "$file.part" "$file"
  fi
  echo "$digest  $file" | sha256sum -c -
}

# Reuse matching system tools. Isolate downloads from the user's default GHCup.
haskell_tool() {
  local name=$1 version=$2 dest=$3
  if [[ $("$name" --numeric-version 2>/dev/null || true) != "$version" ]]; then
    local ghcup="$bin/hekate-ghcup"
    download https://downloads.haskell.org/~ghcup/0.2.6.2/x86_64-linux-ghcup-0.2.6.2 "$ghcup" \
      9ed5da5449b48043a0d17e767c05d2ef585e25a639bb934329496c6d2fad9cf8
    chmod +x "$ghcup"
    GHCUP_INSTALL_BASE_PREFIX="$cache" "$ghcup" install "$name" "$version" --isolate "$dest"
    hash -r
  fi
  "$name" --version
  test "$("$name" --numeric-version)" = "$version"
}
haskell_tool ghc 9.10.3 "$bin/hekate-ghc"
# GHCup requires an empty destination for each isolated install.
haskell_tool cabal 3.16.1.0 "$bin/hekate-cabal"
haskell_tool stack 3.11.1 "$bin/hekate-stack"
stack --version | grep -F 'hpack-0.39.6'

if ! java -version 2>&1 | grep -F 'version "21.0.13.1"'; then
  download 'https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13.1%2B2/OpenJDK21U-jre_x64_linux_hotspot_21.0.13.1_2.tar.gz' \
    "$cache/jre.tar.gz" 18f44fab9065217f3ba61d0eef8a7b5f3c3713aa7293001b0d4ac10ede3850f0
  mkdir -p "$bin/hekate-java"
  tar -xzf "$cache/jre.tar.gz" --strip-components=1 -C "$bin/hekate-java"
  hash -r
fi
java -version
java -version 2>&1 | grep -F 'version "21.0.13.1"'
download https://github.com/tlaplus/tlaplus/releases/download/v1.8.0/tla2tools.jar "$TLA2TOOLS" \
  9b36e67cd0e1200c7c9cb7cb33ee3b23ace9df55d15e90a9a939f04a5a771ea1

if [[ ! -f $CABAL_DIR/config ]]; then
  cabal user-config init
  sed -i 's|http://hackage.haskell.org/|https://hackage.haskell.org/|' "$CABAL_DIR/config"
fi
if [[ ! -f $CABAL_DIR/packages/hackage.haskell.org/01-index.cache ]]; then cabal update; fi
# Include the peer-only dependencies before any offline Cabal or direct GHC run.
cabal build -j"$BUILD_JOBS" --enable-tests -fwire-tests --only-dependencies all
db=$(cabal path --output-format=json | python3 -c 'import json,sys; print(json.load(sys.stdin)["compiler"]["store-path"]+"/package.db")')
for dep in aeson base64-bytestring scientific wai warp http-types case-insensitive; do
  ghc-pkg --package-db="$db" field "$dep" id
done
stack --system-ghc --no-install-ghc -j"$BUILD_JOBS" test --only-dependencies
{
  printf 'export PATH=%q:$PATH\n' "$tool_path"
  printf 'export STACK_ROOT=%q CABAL_DIR=%q TLA2TOOLS=%q GHC_ENVIRONMENT=-\n' "$STACK_ROOT" "$CABAL_DIR" "$TLA2TOOLS"
  echo 'unset CABAL_CONFIG GHC_PACKAGE_PATH STACK_YAML MCP_DEMO_STORE'
} > .hekate/env
