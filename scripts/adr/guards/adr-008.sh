#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_file scripts/verify.sh
require_file scripts/verify/lib.sh
[ -x scripts/verify.sh ] || fail "scripts/verify.sh must be executable"

for gate in guards kit-test coverage ios-build ios-test ui-test release-build macos-build macos-test project-drift; do
  file="scripts/verify/${gate}.sh"
  require_file "$file"
  [ -x "$file" ] || fail "$file must be executable"
  grep -qE "^[[:space:]]+add_gate $gate$" scripts/verify.sh || fail "scripts/verify.sh does not wire gate: $gate"
done

grep -q -- '--all' scripts/verify.sh || fail "verify.sh must support --all"
grep -q -- '--scope=' scripts/verify.sh || fail "verify.sh must support --scope="
grep -q -- '--only=' scripts/verify.sh || fail "verify.sh must support --only="
grep -q -- '--list' scripts/verify.sh || fail "verify.sh must support --list"
grep -q 'HAS_MAC' scripts/verify.sh || fail "verify.sh must scope macOS gates"
grep -q 'HAS_MAC' scripts/verify/lib.sh || fail "verify scope detection must cover macOS changes"

ok "change-scoped verification harness intact"
