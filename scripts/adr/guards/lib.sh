#!/usr/bin/env bash
# Shared helpers for the ADR guards. Every guard sources this file.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

fail() {
  echo "ERROR: $*" >&2
  exit 1
}

ok() {
  echo "OK - $*"
}

require_file() {
  [ -e "$1" ] || fail "missing required file: $1"
}

# Search Swift production code (Tests directories excluded) while ignoring
# full-line comments so documentation about a banned symbol isn't a hit.
swift_grep() {
  local pattern="$1"
  shift
  find "$@" -name '*.swift' \
    -not -path '*/Tests/*' \
    -not -path '*/.build/*' \
    -not -path '*/DerivedData/*' 2>/dev/null \
    | sort \
    | while IFS= read -r file; do
        [ -n "$file" ] || continue
        sed -E '/^[[:space:]]*\/\//d' "$file" \
          | grep -nE "$pattern" \
          | awk -v f="$file" '{print f ":" $0}' || true
      done
}
