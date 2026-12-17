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

python3 -c "
import json, pathlib, sys
manifest = json.loads(pathlib.Path('Packages/MarinerKit/Tests/MarinerKitTests/Fixtures/openapi-used.json').read_text())
fixtures = json.loads(pathlib.Path('Packages/MarinerKit/Tests/MarinerKitTests/Fixtures/openapi-dto-fixtures.json').read_text())
assert manifest.get('endpoints'), 'manifest endpoints empty'
assert manifest.get('dtos'), 'manifest dtos empty'
assert set(manifest['dtos']) == set(fixtures), 'DTO manifest and fixtures keys differ'
assert all(e.get('used_by') for e in manifest['endpoints']), 'endpoint missing used_by'
" || fail "OpenAPI contract manifest is structurally invalid"

spec="${MARINER_OPENAPI_SPEC:-}"
if [ -z "$spec" ] && [ -f /Users/nouralhadi/Desktop/Mariner/mariner/openapi/spec.json ]; then
  spec=/Users/nouralhadi/Desktop/Mariner/mariner/openapi/spec.json
fi
if [ -n "$spec" ] && [ -f "$spec" ]; then
  python3 scripts/contracts/refresh_openapi_manifest.py --spec "$spec" --check >/dev/null \
    || fail "checked-in contract manifest is stale against $spec; run scripts/contracts/refresh_openapi_manifest.py"
fi

ok "OpenAPI contract manifest and endpoint catalog guard intact"
