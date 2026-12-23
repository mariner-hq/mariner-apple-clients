#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

OFFLINE="Packages/MarinerKit/Sources/MarinerKit/Stores/OfflineDownloads.swift"
STORE="Packages/MarinerKit/Sources/MarinerKit/Stores/DownloadsStore.swift"
SESSION="Packages/MarinerKit/Sources/MarinerKit/Session/SessionStore.swift"
OWNER="Packages/MarinerKit/Sources/MarinerKit/Session/SessionDownloads.swift"
ROOT_VIEW="Mariner/App/RootView.swift"
MAC_ROOT="MarinerMac/App/MacRootView.swift"

for file in "$OFFLINE" "$STORE" "$SESSION" "$OWNER" "$ROOT_VIEW" "$MAC_ROOT"; do
  require_file "$file"
done

grep -q 'accountDirectory' "$OFFLINE" || fail "offline layout must provide accountDirectory(serverURL:userID:)"
grep -q 'isExcludedFromBackup' "$OFFLINE" || fail "offline files must be excluded from backup"
grep -q 'protectionKey' "$OFFLINE" || fail "offline files must set file protection"
grep -q 'safeComponent' "$OFFLINE" || fail "offline path components must be sanitized"
grep -q 'SHA256' "$OFFLINE" || fail "account keys must use collision-resistant digests"
grep -q '"v2-' "$OFFLINE" || fail "account keys must stay in the versioned digest layout"
grep -q 'func clearLocalCopies' "$STORE" || fail "DownloadsStore must retain verified account removal"
grep -q 'onVerified' "$STORE" || fail "verified removal must clear intents inside the purge barrier"
grep -q 'func delete(' "$STORE" || fail "DownloadsStore must support explicit local deletion"
grep -q 'func saveLocalResume' "$STORE" || fail "DownloadsStore must preserve local resume"

sign_out_body="$(sed -n '/public func signOut()/,/^    }/p' "$SESSION")"
printf '%s\n' "$sign_out_body" | grep -Fq 'downloads?.invalidate()' \
  || fail "sign-out must revoke and cancel downloads synchronously"
printf '%s\n' "$sign_out_body" | grep -Fq 'teardown = onSessionTeardown?(active)' \
  || fail "sign-out must start playback teardown"
printf '%s\n' "$sign_out_body" | grep -Fq 'persistence.clear()' \
  || fail "sign-out must clear credentials immediately"
if printf '%s\n' "$sign_out_body" | grep -Eq 'clearLocalCopies|offline\.purge|removeOfflineCopies|pendingOfflineRemoval'; then
  fail "explicit sign-out must never purge copies or record a deletion intent"
fi
if grep -Fq 'clearLocalCopies' "$SESSION" || grep -Fq 'offline.purge' "$SESSION" \
  || grep -Fq 'removeOfflineCopies' "$SESSION"; then
  fail "SessionStore must not purge offline copies"
fi

grep -Fq 'guard defaults.string(forKey: key(downloads)) != nil else { return downloads }' "$OWNER" \
  || fail "legacy pending removal must be scoped to the exact account directory"
grep -Fq '_ = purge(downloads)' "$OWNER" \
  || fail "legacy recorded deletion intents must be honored on account open"
grep -Fq 'downloads.clearLocalCopies' "$OWNER" \
  || fail "legacy cleanup must revoke and purge through the store"
grep -Fq 'defaults.removeObject(forKey: key)' "$OWNER" \
  || fail "legacy removal marker must be cleared after verified success"

purge_hits="$(swift_grep 'clearLocalCopies\(' Packages/MarinerKit/Sources || true)"
other_purge="$(printf '%s\n' "$purge_hits" | grep -v 'DownloadsStore.swift' | grep -v 'SessionDownloads.swift' || true)"
[ -z "$other_purge" ] || fail "whole-account purge must stay limited to legacy pending cleanup: $other_purge"

grep -Fq 'DownloadsStore(serverURL: session.serverURL, userID: session.user.id' "$OWNER" \
  || fail "downloads must be account scoped"
grep -Fq 'downloads = next.map(offline.open)' "$SESSION" \
  || fail "SessionStore must own downloads across windows"
grep -Fq 'downloads?.invalidate()' "$SESSION" \
  || fail "retiring a session must revoke its downloads"
grep -Fq 'let downloads = session.downloads' "$ROOT_VIEW" \
  || fail "the shell must use the session downloads"
grep -Fq '.environment(downloads)' "$ROOT_VIEW" \
  || fail "the signed-in shell must inject the shared DownloadsStore"
grep -Fq '.id(active.id)' "$ROOT_VIEW" \
  || fail "key the shell to the session identity"
grep -Fq 'store.signOut(for: session.client)' Mariner/Features/Account/AccountView.swift \
  || fail "sign-out must identify the originating client"
grep -Fq 'store.signOut(for: client)' MarinerMac/Features/Account/MacAccountActions.swift \
  || fail "Mac sign-out must route through the session store"

unsafe="$(swift_grep 'DownloadsStore\(|\.stopMonitoring\(|\.handleUnauthorized\([[:space:]]*\)|\.signOut\([[:space:]]*\)' Mariner || true)"
[ -z "$unsafe" ] || fail "views must respect session ownership: $unsafe"
grep -Eq 'downloads\.localURL' \
  Mariner/Features/Player/PlayerView.swift \
  Mariner/Features/Player/PlayerSession.swift \
  || fail "offline playback must resolve copies through the session DownloadsStore"

ok "offline download retention and isolation guard intact"
