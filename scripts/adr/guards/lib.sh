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

# Run a grep stage where exit 1 means expected no-match or no output.
# Propagate grep errors (2+) so pipelines fail closed under pipefail.
grep_filter() {
  local rc=0
  grep "$@" || rc=$?
  if [ "$rc" -gt 1 ]; then
    return "$rc"
  fi
  return 0
}

# Bounded batch limits shared by the guard scans. Defaults stay well below
# ARG_MAX; tests may lower them to force multiple batches.
GUARD_BATCH_FILES="${MARINER_GUARD_BATCH_FILES:-256}"
case "$GUARD_BATCH_FILES" in
  ''|0*|*[!0-9]*) GUARD_BATCH_FILES=256 ;;
esac
GUARD_BATCH_BYTES="${MARINER_GUARD_BATCH_BYTES:-65536}"
case "$GUARD_BATCH_BYTES" in
  ''|0*|*[!0-9]*) GUARD_BATCH_BYTES=65536 ;;
esac

# Search Swift production code (Tests directories excluded) while ignoring
# full-line comments so documentation about a banned symbol isn't a hit.
# Files are scanned in bounded batches with grep ERE semantics preserved.
swift_grep() {
  local pattern="$1"
  shift
  local listing=""
  local listing_rc=0
  listing="$(find "$@" -name '*.swift' \
    -not -path '*/Tests/*' \
    -not -path '*/.build/*' \
    -not -path '*/DerivedData/*' 2>/dev/null | sort)" || listing_rc=$?
  if [ -z "$listing" ]; then
    return "$listing_rc"
  fi

  local -a files=()
  local file
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    files+=("$file")
  done <<< "$listing"
  if [ "${#files[@]}" -eq 0 ]; then
    return "$listing_rc"
  fi

  local scan_rc=0
  {
    local -a batch=()
    local chars=0
    local call_rc=0
    for file in "${files[@]}"; do
      batch+=("$file")
      chars=$((chars + ${#file} + 1))
      if [ "${#batch[@]}" -ge "$GUARD_BATCH_FILES" ] || [ "$chars" -ge "$GUARD_BATCH_BYTES" ]; then
        call_rc=0
        grep -Hn --null -E -e "$pattern" -- "${batch[@]}" || call_rc=$?
        if [ "$call_rc" -gt 1 ]; then
          exit "$call_rc"
        fi
        batch=()
        chars=0
      fi
    done
    if [ "${#batch[@]}" -gt 0 ]; then
      call_rc=0
      grep -Hn --null -E -e "$pattern" -- "${batch[@]}" || call_rc=$?
      if [ "$call_rc" -gt 1 ]; then
        exit "$call_rc"
      fi
    fi
  } | tr '\0' '\n' | awk '
    function open_source(path) {
      if (open_path != "") close(open_path)
      open_path = path
      scanned = 0
      comments = 0
    }
    function filtered_line(path, target) {
      if (open_path != path || target < scanned) open_source(path)
      while (scanned < target) {
        if ((getline source_line < path) <= 0) break
        scanned++
        if (source_line ~ /^[[:space:]]*\/\//) comments++
      }
      return target - comments
    }
    pending == "" {
      if ($0 ~ /^Binary file .* matches$/) {
        path = substr($0, 13, length($0) - 20)
        print path ":Binary file (standard input) matches"
        next
      }
      pending = $0
      next
    }
    {
      path = pending
      pending = ""
      rest = $0
      colon = index(rest, ":")
      if (colon == 0) next
      number = substr(rest, 1, colon - 1)
      if (number !~ /^[0-9]+$/) next
      content = substr(rest, colon + 1)
      if (content ~ /^[[:space:]]*\/\//) next
      print path ":" filtered_line(path, number + 0) ":" content
    }
    END {
      if (open_path != "") close(open_path)
    }
  ' || scan_rc=$?
  if [ "$scan_rc" -ne 0 ]; then
    return "$scan_rc"
  fi
  return "$listing_rc"
}
