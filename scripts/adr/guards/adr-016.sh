#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_file Packages/MarinerKit/Sources/MarinerKit/API/MarinerEndpoint.swift
require_file Packages/MarinerKit/Tests/MarinerKitTests/Fixtures/openapi-used.json
require_file Packages/MarinerKit/Tests/MarinerKitTests/Fixtures/openapi-dto-fixtures.json
require_file Packages/MarinerKit/Tests/MarinerKitTests/ContractTests.swift
require_file scripts/contracts/refresh_openapi_manifest.py
[ -x scripts/contracts/refresh_openapi_manifest.py ] || fail "contract refresh script must be executable"

grep -q '@Test' Packages/MarinerKit/Tests/MarinerKitTests/ContractTests.swift || fail "ContractTests must contain Swift Testing tests"
grep -q 'clientEndpointsMatchManifest' Packages/MarinerKit/Tests/MarinerKitTests/ContractTests.swift || fail "ContractTests must verify client endpoints against manifest"
grep -q 'MarinerEndpoint' Packages/MarinerKit/Sources/MarinerKit/API/MarinerEndpoint.swift || fail "endpoint catalog missing"

python3 scripts/contracts/refresh_openapi_manifest.py --pinned
python3 -B scripts/contracts/test_openapi_manifest.py
if [ "${MARINER_OPENAPI_SPEC+x}" = x ]; then
  python3 scripts/contracts/refresh_openapi_manifest.py --spec "$MARINER_OPENAPI_SPEC" --check
fi

ok "OpenAPI contract manifest and endpoint catalog guard intact"
