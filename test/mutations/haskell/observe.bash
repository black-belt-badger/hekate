# Sourced by the trial's Bash child. Leave nested shells alone.
unset BASH_ENV

ghc() {
  if [[ ${1:-} == --version ]]; then
    command ghc "$@"
    return
  fi
  local code=0
  command ghc "$@" || code=$?
  printf '%s\n' "$code" > "$HEKATE_TRIAL_COMPILER"
  return "$code"
}

timeout() {
  # Only the selected detector uses timeout in the supported source.sh mode.
  # A marker on the same pipe orders diagnostics across the compile boundary.
  if [[ -s $HEKATE_COMPILED ]]; then
    printf '\0%s\0' "$HEKATE_TRIAL_MARKER" >&2
  fi
  command timeout --foreground "$@"
}
