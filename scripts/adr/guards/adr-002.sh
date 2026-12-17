#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

API_DIR="Packages/MarinerKit/Sources/MarinerKit/API"
require_file "$API_DIR/MarinerClient.swift"
require_file "$API_DIR/ServerAddress.swift"

forbidden='(URLSession|URLRequest|URLComponents|dataTask)'
kit_forbidden='(URLRequest|URLComponents|dataTask|URLSession\(|\.data\(for:)'
app_hits="$(swift_grep "$forbidden" Mariner || true)"
[ -z "$app_hits" ] || fail "networking primitives outside MarinerKit/API: $app_hits"

kit_hits="$(swift_grep "$kit_forbidden" Packages/MarinerKit/Sources | grep -v "^${API_DIR}/" || true)"
[ -z "$kit_hits" ] || fail "networking primitives outside MarinerKit/API: $kit_hits"

header_hits="$(swift_grep '"(Authorization|Bearer |X-Mariner-Device)"' Mariner Packages/MarinerKit/Sources \
  | grep -v "^${API_DIR}/" || true)"
[ -z "$header_hits" ] || fail "auth headers may only be built in MarinerKit/API: $header_hits"

helper_hits="$(swift_grep '\.(makeRequest|encodeBody|pathComponent|perform)\(' Mariner Packages/MarinerKit/Sources \
  | grep -v "^${API_DIR}/" || true)"
[ -z "$helper_hits" ] || fail "transport helpers may only be used inside MarinerKit/API: $helper_hits"

client="$API_DIR/MarinerClient.swift"
grep -q '"Authorization"' "$client" || fail "MarinerClient must send Authorization"
grep -q '"X-Mariner-Device"' "$client" || fail "MarinerClient must send the device token header"
grep -q 'shouldAuthenticate' "$client" || fail "MarinerClient must scope credentials to the server host"
grep -q 'case credentials' "$client" || fail "MarinerClient must distinguish login 401 from session expiry"
grep -q 'secureConnectionFailed' "$client" || fail "MarinerClient must explain TLS/HTTP scheme mismatch"

ok "networking boundary and API contract intact"
