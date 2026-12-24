#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"
python3 scripts/adr/adr.py check
bash scripts/adr/run-guards.sh
python3 -B scripts/verify/test_guard_scan_harness.py
python3 -B scripts/verify/test_ui_harness.py
python3 -B scripts/verify/test_coverage_harness.py
python3 -B scripts/verify/test_build_gates.py
python3 -B scripts/verify/test_gate_scheduler.py
python3 -B scripts/ci/test_ci_harness.py
