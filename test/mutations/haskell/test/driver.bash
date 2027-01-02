set -euo pipefail
mode=$1
evidence=$2
if [[ $mode == preflight ]]; then
  printf 'setup failed before compiler launch\n' >&2
  exit 1
fi

# The compiler is a local executable with ordinary stdout, stderr and status.
cat > ghc <<'COMPILER'
#!/usr/bin/env bash
printf 'compiler output\n'
if [[ $1 == early ]]; then printf 'ordinary expected failure\n' >&2; fi
if [[ $1 == compiler ]]; then printf 'compiler failed\n' >&2; exit 1; fi
COMPILER
chmod +x ghc
export PATH="$PWD:$PATH"
if [[ $mode != absent ]]; then : > "$HEKATE_COMPILED"; fi
ghc "$mode"
case $mode in
  absent|empty) ;;
  *) printf 'compiled synthetic\n' > "$HEKATE_COMPILED" ;;
esac
export mode evidence
export leader=$$
limit=15
if [[ $mode == detector-timeout ]]; then limit=0.1; fi
timeout "$limit" bash -c '
  case $mode in
    control|survived) exit 0 ;;
    detected) echo "ordinary expected failure" >&2; exit 1 ;;
    stdout) echo "ordinary expected failure"; exit 1 ;;
    prefix) echo "prefix ordinary expected failure" >&2; exit 1 ;;
    wrong-exit) echo "ordinary expected failure" >&2; exit 2 ;;
    detector-timeout) exec sleep 15 ;;
    complete|expire|interrupt-*)
      sleep 30 &
      child=$!
      echo "child starting" >&2
      printf "%s\n" "$PWD" "$leader" "$child" > "$evidence/pending"
      mv "$evidence/pending" "$evidence/ready"
      if [[ $mode != complete ]]; then wait "$child"; fi
      ;;
    *) echo unrelated >&2; exit 1 ;;
  esac'
