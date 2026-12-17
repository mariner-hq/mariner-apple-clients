#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode
swift test --package-path Packages/MarinerKit
