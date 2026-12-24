#!/usr/bin/env bash
# Scoped verification gate for mariner-ios (ADR-008).
#
# Each gate lives in scripts/verify/ and can be run on its own:
#
#   bash scripts/verify/kit-test.sh
#   bash scripts/verify/ios-build.sh
#   bash scripts/verify/ios-test.sh
#   bash scripts/verify/ui-test.sh
#   bash scripts/verify/coverage.sh
#   bash scripts/verify/guards.sh
#   bash scripts/verify/project-drift.sh
#   bash scripts/verify/release-build.sh
#   bash scripts/verify/macos-build.sh
#   bash scripts/verify/macos-test.sh
#
# Flags:
#   --all                 run every gate regardless of the diff
#   --scope=kit|app|mac|docs|all  force a scope, skipping detection
#   --base=<ref>          diff against <ref> instead of HEAD
#   --only=a,b            run only the named gates
#   --skip=a,b            skip the named gates
#   --serial              sequential fallback: gates run one at a time in selection order
#   --jobs=N              cap simultaneous gates in the parallel scheduler (positive integer)
#   --benchmark-shared-build  opt-in benchmark sharing for selected complete build/test pairs
#   --list                print the gates that would run, then exit
#
# Gate names: guards, kit-test, coverage, ios-build, ios-test, ui-test, release-build, macos-build, macos-test, project-drift
set -euo pipefail

. "$(dirname "$0")/verify/lib.sh"

ALL=0
SCOPE=""
BASE="HEAD"
ONLY=""
SKIP=""
SERIAL=0
JOBS=""
JOBS_SET=0
BENCHMARK_SHARED_BUILD=0
LIST=0

while [ $# -gt 0 ]; do
  case "$1" in
    --all) ALL=1 ;;
    --scope=kit|--scope=app|--scope=mac|--scope=docs|--scope=all) SCOPE="${1#--scope=}" ;;
    --scope=*) echo "ERROR: --scope must be one of kit|app|mac|docs|all" >&2; exit 2 ;;
    --base=*) BASE="${1#--base=}" ;;
    --only=*) ONLY="${1#--only=}" ;;
    --skip=*) SKIP="${1#--skip=}" ;;
    --serial) SERIAL=1 ;;
    --jobs=*) JOBS="${1#--jobs=}"; JOBS_SET=1 ;;
    --benchmark-shared-build) BENCHMARK_SHARED_BUILD=1 ;;
    --list) LIST=1 ;;
    *) echo "ERROR: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

if [ "$JOBS_SET" = "1" ]; then
  case "$JOBS" in
    ''|*[!0-9]*) echo "ERROR: --jobs must be a positive integer" >&2; exit 2 ;;
  esac
  jobs_number=$((10#$JOBS))
  if [ "$jobs_number" -lt 1 ]; then
    echo "ERROR: --jobs must be a positive integer" >&2
    exit 2
  fi
  JOBS="$jobs_number"
fi

if ! git rev-parse --verify "$BASE^{commit}" >/dev/null 2>&1; then
  echo "ERROR: --base ref '$BASE' is not a commit" >&2
  exit 2
fi

ALL_GATES=(guards kit-test coverage ios-build ios-test ui-test release-build macos-build macos-test project-drift)

valid_gate() {
  local candidate="$1" gate
  for gate in "${ALL_GATES[@]}"; do
    [ "$candidate" = "$gate" ] && return 0
  done
  return 1
}

if [ -n "$ONLY" ]; then
  IFS=',' read -r -a requested <<< "$ONLY"
  for gate in "${requested[@]}"; do
    valid_gate "$gate" || {
      echo "ERROR: unknown gate '$gate'; valid gates: ${ALL_GATES[*]}" >&2
      exit 2
    }
  done
fi
if [ -n "$SKIP" ]; then
  IFS=',' read -r -a skipped <<< "$SKIP"
  for gate in "${skipped[@]}"; do
    valid_gate "$gate" || {
      echo "ERROR: unknown gate '$gate'; valid gates: ${ALL_GATES[*]}" >&2
      exit 2
    }
  done
fi

detect_scopes "$BASE"

FULL=0
if [ "$ALL" = "1" ] || [ "$SCOPE" = "all" ]; then
  HAS_KIT=1
  HAS_APP=1
  HAS_MAC=1
  HAS_PROJECT=1
  FULL=1
fi
if [ "$SCOPE" = "kit" ]; then
  HAS_KIT=1; HAS_APP=0; HAS_MAC=0; HAS_PROJECT=0
fi
if [ "$SCOPE" = "app" ]; then
  HAS_KIT=0; HAS_APP=1; HAS_MAC=1; HAS_PROJECT=0
fi
if [ "$SCOPE" = "mac" ]; then
  HAS_KIT=0; HAS_APP=0; HAS_MAC=1; HAS_PROJECT=0
fi
if [ "$SCOPE" = "docs" ]; then
  HAS_KIT=0; HAS_APP=0; HAS_MAC=0; HAS_PROJECT=0
fi

normalize_env_flag() {
  printf '%s' "$1" | LC_ALL=C sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | LC_ALL=C tr '[:upper:]' '[:lower:]'
}

# --all and --scope=all are release gates, and CI fails closed too: never let a
# local journey, partition or partition-report selector silently narrow the UI
# gate. Internal CI UI partitions use the dedicated standalone ui-test.sh.
full_fail_closed="$FULL"
require_all_normalized="$(normalize_env_flag "${MARINER_UI_REQUIRE_ALL:-}")"
ci_normalized="$(normalize_env_flag "${CI:-}")"
github_actions_normalized="$(normalize_env_flag "${GITHUB_ACTIONS:-}")"
case "$require_all_normalized" in
  1|true|yes) full_fail_closed=1 ;;
esac
case "$ci_normalized" in
  1|true|yes) full_fail_closed=1 ;;
esac
case "$github_actions_normalized" in
  1|true|yes) full_fail_closed=1 ;;
esac
if [ "$full_fail_closed" = "1" ]; then
  if [ "${MARINER_UI_ONLY_TEST+x}" = "x" ] || [ "${MARINER_UI_TESTS+x}" = "x" ] || [ "${MARINER_UI_PARTITION+x}" = "x" ] || [ "${MARINER_UI_PARTITION_REPORT+x}" = "x" ] || [ "${MARINER_UI_PARTITIONS_FILE+x}" = "x" ] || [ -n "$ONLY" ] || [ -n "$SKIP" ]; then
    echo "ERROR: full verification cannot be narrowed by --only, --skip, MARINER_UI_ONLY_TEST, MARINER_UI_TESTS, MARINER_UI_PARTITION, MARINER_UI_PARTITION_REPORT or MARINER_UI_PARTITIONS_FILE" >&2
    exit 2
  fi
  export MARINER_UI_REQUIRE_ALL=1
fi

gates=()
add_gate() { gates+=("$1"); }

if [ -n "$ONLY" ]; then
  IFS=',' read -r -a requested <<< "$ONLY"
  for gate in "${requested[@]}"; do
    gates+=("$gate")
  done
else
  # Guards always run: they enforce ADR format and code invariants even on
  # docs-only changes.
  add_gate guards
  if [ "$HAS_KIT" = "1" ]; then
    add_gate kit-test
    add_gate coverage
  fi
  if [ "$HAS_APP" = "1" ]; then
    add_gate ios-build
    add_gate ios-test
    add_gate ui-test
    add_gate release-build
  fi
  if [ "$HAS_MAC" = "1" ]; then
    add_gate macos-build
    add_gate macos-test
  fi
  if [ "$HAS_PROJECT" = "1" ]; then
    add_gate project-drift
  fi
fi

if [ -n "$SKIP" ]; then
  IFS=',' read -r -a skipped <<< "$SKIP"
  kept=()
  for gate in "${gates[@]}"; do
    drop=0
    for s in "${skipped[@]}"; do [ "$gate" = "$s" ] && drop=1; done
    [ "$drop" = "0" ] && kept+=("$gate")
  done
  gates=("${kept[@]}")
fi

echo ""
echo "=== Mariner Apple platforms verification (scoped, ADR-008) ==="
echo ""
if [ -n "$CHANGED" ]; then
  echo "Changed paths (vs $BASE):"
  while IFS= read -r f; do [ -n "$f" ] && echo "  $f"; done <<< "$CHANGED"
  echo ""
fi
if [ "${#gates[@]}" -eq 0 ]; then
  echo "No gates selected -- use --all or --only=<gate>."
  exit 0
fi
echo "Gates: ${gates[*]}"
echo ""

if [ "$LIST" = "1" ]; then
  exit 0
fi

require_file "scripts/verify/gate_scheduler.py"

scheduler_args=(
  --root "$ROOT"
  --logs "$LOGS"
  --base "$BASE"
  --scope "${SCOPE:-auto}"
  --only "$ONLY"
  --skip "$SKIP"
)
if [ "$FULL" = "1" ]; then
  scheduler_args+=(--full)
fi
if [ "$SERIAL" = "1" ]; then
  scheduler_args+=(--serial)
fi
if [ -n "$JOBS" ]; then
  scheduler_args+=(--jobs "$JOBS")
fi
if [ "$BENCHMARK_SHARED_BUILD" = "1" ]; then
  scheduler_args+=(--benchmark-shared-build)
fi

export MARINER_VERIFY_CHANGED="$CHANGED"
exec python3 -B "$ROOT/scripts/verify/gate_scheduler.py" \
  "${scheduler_args[@]}" -- "${gates[@]}"
