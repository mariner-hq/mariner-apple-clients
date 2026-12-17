#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

CATALOG="Packages/MarinerKit/Localization/catalog.json"
GENERATOR="scripts/localization/generate.py"
require_file "$CATALOG"
require_file "$GENERATOR"

python3 "$GENERATOR" --check >/dev/null || fail "localization catalogues are stale; run scripts/localization/generate.py"

ok "generated localization catalogues are current"
