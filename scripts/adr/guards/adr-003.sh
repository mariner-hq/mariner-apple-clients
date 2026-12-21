#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

SESSION_DIR="Packages/MarinerKit/Sources/MarinerKit/Session"
require_file "$SESSION_DIR/SessionStore.swift"
require_file "$SESSION_DIR/SessionPersistence.swift"

grep -q 'kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly' "$SESSION_DIR/SessionPersistence.swift" \
  || fail "session persistence must use device-only Keychain accessibility"
grep -q 'kSecClassGenericPassword' "$SESSION_DIR/SessionPersistence.swift" \
  || fail "session persistence must use a Keychain generic-password item"

secret_defaults="$(swift_grep '(@AppStorage|UserDefaults)[^\n]*([Tt]oken|[Pp]assword|[Ss]ecret|[Cc]redential)' Mariner MarinerMac Packages/MarinerKit/Sources || true)"
[ -z "$secret_defaults" ] || fail "secrets must not be stored in UserDefaults/@AppStorage: $secret_defaults"

persisted_password="$(swift_grep '(let|var)[[:space:]]+[A-Za-z_]*[Pp]assword|[Pp]assword:' "$SESSION_DIR/SessionPersistence.swift" || true)"
[ -z "$persisted_password" ] || fail "passwords must never be persisted: $persisted_password"

store="$SESSION_DIR/SessionStore.swift"
grep -q 'func validateRestoredSession' "$store" || fail "SessionStore must validate restored sessions"
grep -q 'func handleUnauthorized' "$store" || fail "SessionStore must own 401 handling"
grep -q 'func signOut' "$store" || fail "SessionStore must own sign-out"

ok "session and credential boundary intact"
