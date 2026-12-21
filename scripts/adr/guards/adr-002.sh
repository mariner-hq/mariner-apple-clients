#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

API_DIR="Packages/MarinerKit/Sources/MarinerKit/API"
require_file "$API_DIR/MarinerClient.swift"
require_file "$API_DIR/ServerAddress.swift"

forbidden='(URLSession|URLRequest|URLComponents|dataTask)'
kit_forbidden='(URLRequest|URLComponents|dataTask|URLSession\(|\.(data|download|bytes)\(for:)'
app_hits="$(swift_grep "$forbidden" Mariner MarinerMac || true)"
[ -z "$app_hits" ] || fail "networking primitives outside MarinerKit/API: $app_hits"

kit_hits="$(swift_grep "$kit_forbidden" Packages/MarinerKit/Sources | grep -v "^${API_DIR}/" || true)"
[ -z "$kit_hits" ] || fail "networking primitives outside MarinerKit/API: $kit_hits"

header_hits="$(swift_grep '"(Authorization|Bearer |X-Mariner-Device)"' Mariner MarinerMac Packages/MarinerKit/Sources \
  | grep -v "^${API_DIR}/" || true)"
[ -z "$header_hits" ] || fail "auth headers may only be built in MarinerKit/API: $header_hits"

helper_hits="$(swift_grep '\.(makeRequest|makeImageRequest|encodeBody|pathComponent|perform|longLivedSession|waitBeforeRetry)\(' Mariner MarinerMac Packages/MarinerKit/Sources \
  | grep -v "^${API_DIR}/" || true)"
[ -z "$helper_hits" ] || fail "transport helpers may only be used inside MarinerKit/API: $helper_hits"

requests="$API_DIR/MarinerClient+Requests.swift"
responses="$API_DIR/MarinerClient+Responses.swift"
grep -q '"Authorization"' "$requests" || fail "MarinerClient must send Authorization"
grep -q '"X-Mariner-Device"' "$requests" || fail "MarinerClient must send the device token header"
grep -q 'shouldAuthenticate(url)' "$requests" || fail "MarinerClient must scope credentials to the server host"
grep -q 'case credentials' "$responses" || fail "MarinerClient must distinguish login 401 from session expiry"
grep -q 'secureConnectionFailed' "$responses" || fail "MarinerClient must explain TLS/HTTP scheme mismatch"
for area in Execution Sessions; do
  grep -q 'MarinerRedirectPolicy(scope: scope)' "$API_DIR/MarinerClient+$area.swift" \
    || fail "$area must use the scoped redirect policy"
done

ok "networking boundary and API contract intact"
