#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_file Packages/MarinerKit/Sources/MarinerKit/Stores/AccountStore.swift
require_file Packages/MarinerKit/Sources/MarinerKit/Stores/DevicesStore.swift
require_file Packages/MarinerKit/Sources/MarinerKit/Stores/CollectionsStore.swift
require_file Packages/MarinerKit/Sources/MarinerKit/Stores/SmartPlaylistsStore.swift
require_file Packages/MarinerKit/Sources/MarinerKit/Stores/DownloadsStore.swift
require_file Packages/MarinerKit/Sources/MarinerKit/Stores/PartiesStore.swift

mutations='client\.(updateProfile|changePassword|overridePin|renameDevice|mergeDevice|revokeDevice|updateSmartPlaylist|createSmartPlaylist|deleteSmartPlaylist|createCollection|renameCollection|deleteCollection|addCollectionItem|addCollectionShow|removeCollectionItem|setPreference|deletePreference|requestDownload|cancelDownload|retryDownload|deleteDownload|createParty|joinParty|leaveParty|setPartyReady|startParty|sendPartyChat|controlParty)'
hits="$(swift_grep "$mutations" Mariner/Features MarinerMac | grep -vE '/[A-Za-z0-9]+Model\.swift:' || true)"
[ -z "$hits" ] || fail "feature views must mutate through stores/feature models: $hits"

ok "view coordination and store ownership guard intact"
