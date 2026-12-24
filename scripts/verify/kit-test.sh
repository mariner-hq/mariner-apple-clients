#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
ensure_xcode

# Keep the uninstrumented suite on its own reusable scratch root so alternating
# kit-test and coverage runs do not invalidate each other's build cache.
scratch="$ROOT/.build/swiftpm/kit-test"

# Stream the full Swift Testing output to the gate's stdout so verify.sh keeps
# diagnostics and counts in the outer log, while a temporary copy backs the
# nonzero-summary check without storing a duplicate persistent log.
output="$(mktemp "${TMPDIR:-/tmp}/mariner-kit-test.XXXXXX")"
trap 'rm -f "$output"' EXIT

if ! swift test --package-path Packages/MarinerKit --scratch-path "$scratch" --configuration debug 2>&1 | tee "$output"; then
  echo "ERROR: kit-test failed; Swift test output is above" >&2
  exit 1
fi

require_swift_testing_summary "$output" "kit-test"
echo "OK - MarinerKit Swift Testing suite passed"
