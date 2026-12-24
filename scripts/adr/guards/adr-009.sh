#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_file .agents/decisions/README.md
require_file docs/architecture.md
require_file docs/testing.md
require_file README.md
require_file AGENTS.md

grep -q '.agents/decisions/README.md' README.md || fail "README.md must link the ADR index"
grep -q '.agents/decisions/README.md' AGENTS.md || fail "AGENTS.md must link the ADR index"
grep -q 'scripts/adr/adr.py' AGENTS.md || fail "AGENTS.md must document the ADR tooling"

python3 scripts/adr/adr.py index >/dev/null || fail "ADR index is stale; run: python3 scripts/adr/adr.py index --write"

# No em dashes anywhere in the repository (ADR-009 rule 6). Patterns are built
# dynamically so this guard's own source does not self-match.
EM_DASH=$'\xe2\x80\x94'
MDASH_ENTITY='&md'"ash;"
MDASH_NUMERIC='&#82'"12;"
em_pattern="${EM_DASH}|${MDASH_ENTITY}|${MDASH_NUMERIC}"

files=()
while IFS= read -r file; do
  [ -n "$file" ] || continue
  case "$file" in
    *.png|*.jpg|*.jpeg|*.webp|*.woff2|*.pdf|*.gif|*.ico|*.zip|*.tar|*.gz) continue ;;
  esac
  files+=("$file")
done < <(find . \( -type d \( -name .git -o -name .build -o -name DerivedData -o -name xcuserdata \) -prune \) \
  -o -type f -print | sort)

hits=""
scan_rc=0
if [ "${#files[@]}" -gt 0 ]; then
  hits="$({
    batch=()
    chars=0
    call_rc=0
    for file in "${files[@]}"; do
      batch+=("$file")
      chars=$((chars + ${#file} + 1))
      if [ "${#batch[@]}" -ge "$GUARD_BATCH_FILES" ] || [ "$chars" -ge "$GUARD_BATCH_BYTES" ]; then
        call_rc=0
        grep -HInE --null -e "$em_pattern" -- "${batch[@]}" || call_rc=$?
        if [ "$call_rc" -gt 1 ]; then
          exit "$call_rc"
        fi
        batch=()
        chars=0
      fi
    done
    if [ "${#batch[@]}" -gt 0 ]; then
      call_rc=0
      grep -HInE --null -e "$em_pattern" -- "${batch[@]}" || call_rc=$?
      if [ "$call_rc" -gt 1 ]; then
        exit "$call_rc"
      fi
    fi
  } | tr '\0' '\n' | awk 'NR % 2 == 0 { print }')" || scan_rc=$?
fi
if [ "$scan_rc" -ne 0 ]; then
  fail "em dash scan failed (grep exited $scan_rc)"
fi

if [ -n "$hits" ]; then
  printf '%s\n' "$hits" >&2
  fail "em dash found (character or entity); use commas, colons, parentheses or -- instead"
fi

ok "documentation, ADR discipline, and typography intact"
