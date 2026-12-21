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
SESSION="Packages/MarinerKit/Sources/MarinerKit/Session/SessionStore.swift"
OWNER="Packages/MarinerKit/Sources/MarinerKit/Session/SessionDownloads.swift"
ROOT_VIEW="Mariner/App/RootView.swift"
grep -Fq 'DownloadsStore(serverURL: session.serverURL, userID: session.user.id' "$OWNER" || fail "downloads must be account scoped"
grep -Fq 'downloads = next.map(offline.open)' "$SESSION" || fail "SessionStore must own downloads across windows"
grep -Fq 'downloads?.invalidate()' "$SESSION" || fail "retiring a session must revoke its downloads"
grep -Fq 'let downloads = session.downloads' "$ROOT_VIEW" || fail "the shell must use the session downloads"
grep -Fq '.environment(downloads)' "$ROOT_VIEW" || fail "the signed-in shell must inject the shared DownloadsStore"
grep -Fq '.id(active.id)' "$ROOT_VIEW" || fail "key the shell to the session identity"
grep -Fq 'store.signOut(for: session.client)' Mariner/Features/Account/AccountView.swift || fail "sign-out must identify the originating client"
grep -Fq 'removeOfflineCopies(downloads)' "$SESSION" || fail "sign-out must schedule offline removal"
grep -Fq 'offline.purge(downloads)' "$SESSION" || fail "sign-out must purge local offline copies"
grep -Fq 'downloads.clearLocalCopies()' "$OWNER" || fail "offline removal must revoke and purge downloads"
grep -Fq 'await removal.value' "$OWNER" || fail "verify offline removal"
unsafe="$(swift_grep 'DownloadsStore\(|\.stopMonitoring\(|\.handleUnauthorized\([[:space:]]*\)|\.signOut\([[:space:]]*\)' Mariner || true)"
[ -z "$unsafe" ] || fail "views must respect session ownership: $unsafe"
grep -Eq 'downloads\.localURL' \
  Mariner/Features/Player/PlayerView.swift \
  Mariner/Features/Player/PlayerSession.swift \
  || fail "offline playback must resolve copies through the session DownloadsStore"

ok "offline download isolation guard intact"
