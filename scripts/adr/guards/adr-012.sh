#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

OFFLINE="Packages/MarinerKit/Sources/MarinerKit/Stores/OfflineDownloads.swift"
STORE="Packages/MarinerKit/Sources/MarinerKit/Stores/DownloadsStore.swift"
require_file "$OFFLINE"
require_file "$STORE"

grep -q 'accountDirectory' "$OFFLINE" || fail "offline layout must provide accountDirectory(serverURL:userID:)"
grep -q 'isExcludedFromBackup' "$OFFLINE" || fail "offline files must be excluded from backup"
grep -q 'protectionKey' "$OFFLINE" || fail "offline files must set file protection"
grep -q 'safeComponent' "$OFFLINE" || fail "offline path components must be sanitized"
grep -q 'clearLocalCopies' "$STORE" || fail "DownloadsStore must support purging local copies"
grep -q 'DownloadsStore(serverURL:' Mariner/App/RootView.swift || fail "the signed-in shell must create an account-scoped DownloadsStore"
grep -q '.environment(downloads)' Mariner/App/RootView.swift || fail "the signed-in shell must inject the shared DownloadsStore"
grep -q 'downloads.clearLocalCopies' Mariner/Features/Account/AccountView.swift || fail "sign-out must purge local offline copies"
grep -q 'downloads.localURL' Mariner/Features/Player/PlayerView.swift || fail "offline playback must resolve copies through the session DownloadsStore"

ok "offline download isolation guard intact"
