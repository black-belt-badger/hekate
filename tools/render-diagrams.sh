#!/usr/bin/env bash
# Run from any directory. The image includes C4-PlantUML, Graphviz and fonts.
set -euo pipefail
case "${1:-}" in ''|--check) ;; *) echo "usage: $0 [--check]" >&2; exit 2 ;; esac
dir=$(cd "$(dirname "$0")/../docs/developer/architecture/diagrams" && pwd)
image=plantuml/plantuml@sha256:88e00271ee81ad30adef459fe640977f30a66d8049239465580c986247753ed5
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
for name in red-context red-containers red-sequence; do
  docker run --rm -i --platform linux/amd64 --network none "$image" \
    -charset UTF-8 -failfast2 -nometadata -tsvg -pipe < "$dir/$name.puml" > "$work/$name.svg"
  if [[ ${1:-} == --check ]]; then
    cmp "$work/$name.svg" "$dir/$name.svg"
  else
    cp "$work/$name.svg" "$dir/$name.svg"
  fi
done
