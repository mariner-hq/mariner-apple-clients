#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

ALLOWLIST="scripts/adr/module-size-allowlist.txt"
require_file "$ALLOWLIST"

# Filename conventions for production Swift files.
while IFS= read -r file; do
  [ -n "$file" ] || continue
  base="$(basename "$file")"
  case "$base" in
    [A-Z][A-Za-z0-9]*.swift) ;;
    *) fail "Swift source filenames must be PascalCase: $file" ;;
  esac
  case "$base" in
    Utils.swift|Helpers.swift|Common.swift|Utilities.swift)
      fail "forbidden helper filename (name it for its responsibility): $file"
      ;;
  esac
done < <(find Mariner MarinerMac Packages/MarinerKit/Sources -name '*.swift' -not -path '*/Tests/*' | sort)

# Banned unsafe / debug calls in production code.
banned='(\btry!|\bas!|fatalError\(|unsafeBitCast\(|\bunsafeFlags\b|(^|[^[:alnum:]_])print\()'
hits="$(swift_grep "$banned" Mariner MarinerMac Packages/MarinerKit/Sources || true)"
[ -z "$hits" ] || fail "banned unsafe/debug call in production code: $hits"

unwrap_hits="$(swift_grep '(\)|\]|[A-Za-z0-9_])![^=]' Mariner MarinerMac Packages/MarinerKit/Sources \
  | grep -v '/Localization/' | grep -vE '"[^"]*![^"]*"' || true)"
[ -z "$unwrap_hits" ] || fail "force unwrap in production code: $unwrap_hits"

# Production file-size budget (~800 lines) with an explicit review allowlist.
while IFS= read -r file; do
  [ -n "$file" ] || continue
  lines="$(wc -l < "$file" | tr -d ' ')"
  if [ "$lines" -gt 800 ]; then
    grep -qx "$file" "$ALLOWLIST" || fail "$file has $lines lines (> 800); split it or add to $ALLOWLIST"
  fi
done < <(find Mariner MarinerMac Packages/MarinerKit/Sources -name '*.swift' -not -path '*/Tests/*' | sort)

ok "code organisation and Swift safety guard intact"
