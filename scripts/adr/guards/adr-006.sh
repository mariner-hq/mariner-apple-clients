#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

ALLOWLIST="scripts/adr/module-size-allowlist.txt"
require_file "$ALLOWLIST"

# Gather production Swift files once, preserving sorted order for all scans.
prod_files=()
while IFS= read -r file; do
  [ -n "$file" ] || continue
  prod_files+=("$file")
done < <(find Mariner MarinerMac Packages/MarinerKit/Sources -name '*.swift' -not -path '*/Tests/*' | sort)

check_file_sizes() {
  local oversized=""
  oversized="$(wc -l -- "$@" | awk '
    {
      if (match($0, /^[[:space:]]*[0-9]+ /)) {
        prefix = substr($0, 1, RLENGTH)
        path = substr($0, RLENGTH + 1)
        gsub(/[[:space:]]/, "", prefix)
        lines = prefix + 0
        if (path != "total" && lines > 800) {
          printf "%d\t%s\n", lines, path
        }
      }
    }
  ')" || fail "could not scan production Swift line counts"
  if [ -n "$oversized" ]; then
    local lines=""
    local offender=""
    while IFS=$'\t' read -r lines offender; do
      [ -n "$offender" ] || continue
      grep -qx "$offender" "$ALLOWLIST" \
        || fail "$offender has $lines lines (> 800); split it or add to $ALLOWLIST"
    done <<< "$oversized"
  fi
}

# Filename conventions for production Swift files.
if [ "${#prod_files[@]}" -gt 0 ]; then
  for file in "${prod_files[@]}"; do
    [ -n "$file" ] || continue
    base="${file##*/}"
    case "$base" in
      [A-Z][A-Za-z0-9]*.swift) ;;
      *) fail "Swift source filenames must be PascalCase: $file" ;;
    esac
    case "$base" in
      Utils.swift|Helpers.swift|Common.swift|Utilities.swift)
        fail "forbidden helper filename (name it for its responsibility): $file"
        ;;
    esac
  done
fi

# Banned unsafe / debug calls in production code.
banned='(\btry!|\bas!|fatalError\(|unsafeBitCast\(|\bunsafeFlags\b|(^|[^[:alnum:]_])print\()'
hits="$(swift_grep "$banned" Mariner MarinerMac Packages/MarinerKit/Sources)"
[ -z "$hits" ] || fail "banned unsafe/debug call in production code: $hits"

unwrap_hits="$(swift_grep '(\)|\]|[A-Za-z0-9_])![^=]' Mariner MarinerMac Packages/MarinerKit/Sources \
  | grep_filter -v '/Localization/' | grep_filter -vE '"[^"]*![^"]*"')"
[ -z "$unwrap_hits" ] || fail "force unwrap in production code: $unwrap_hits"

# Production file-size budget (~800 lines) with an explicit review allowlist.
if [ "${#prod_files[@]}" -gt 0 ]; then
  batch=()
  chars=0
  for file in "${prod_files[@]}"; do
    [ -n "$file" ] || continue
    batch+=("$file")
    chars=$((chars + ${#file} + 1))
    if [ "${#batch[@]}" -ge "$GUARD_BATCH_FILES" ] || [ "$chars" -ge "$GUARD_BATCH_BYTES" ]; then
      check_file_sizes "${batch[@]}"
      batch=()
      chars=0
    fi
  done
  if [ "${#batch[@]}" -gt 0 ]; then
    check_file_sizes "${batch[@]}"
  fi
fi

ok "code organisation and Swift safety guard intact"
