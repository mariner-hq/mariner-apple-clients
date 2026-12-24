---
id: 008
title: "Verification is change-scoped and gates are independently runnable"
status: accepted
area: process
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-008.sh
  - scripts/verify/guards.sh
---

# ADR-008: Verification is change-scoped and gates are independently runnable

## Rule

1. **One verification entry point.** `bash scripts/verify.sh` detects changed
   paths against `HEAD` (including staged and untracked files) and runs the
   applicable gates. Flags: `--all`, `--scope=kit|app|all`, `--base=<ref>`,
   `--only=a,b`, `--skip=a,b`, `--list`.
2. **Gates are standalone scripts.** Every gate lives in `scripts/verify/*.sh`
   and can be run alone: `guards`, `kit-test`, `coverage`, `ios-build`,
   `ios-test`, `ui-test`, `release-build`, `macos-build`, `macos-test`,
   `project-drift`.
3. **Scopes.** Changes under `Packages/MarinerKit/` require `kit-test` and `coverage`;
   changes under `Mariner/`, `MarinerTests/`, `MarinerUITests/` or to the UI
   harness require `ios-build`, `ios-test`, `ui-test` and `release-build`;
   changes under `MarinerMac/`, `MarinerMacTests/` or to the macOS gate scripts
   require `macos-build` and `macos-test`; changes to `project.yml` or
   `Mariner.xcodeproj/` require both app sets plus `project-drift`;
   docs/infra-only changes still run `guards`. Guards always run.
4. **A task is not done until applicable gates pass.** Never mark work complete
   with a failing gate; do not disable checks to silence warnings -- fix the
   violation. Warnings in app builds fail `ios-build`, `macos-build` and
   `macos-test`.
5. **`--all` is the release gate.** It runs every gate including macOS hosted
   tests and simulator UI automation. Physical-device checks remain in
   `docs/testing.md`.

6. **Parallel execution retains all evidence.** One scheduler owns a checkout
   at a time. Every selected gate must run with fresh, intact logs. UI lanes
   must prove the selected journeys passed exactly once and confirm cleanup.
   Reuse compiled products only, never cached test results.

## Enforcement

- `scripts/adr/guards/adr-008.sh` -- verifies `scripts/verify.sh`, its gate
  files and executable bits, and that all gate names are wired.
- `scripts/verify/guards.sh` -- runs ADR checks and scheduler, build, coverage
  and UI harness regression tests.

## Consequences

- Kit-only changes and docs edits do not boot a simulator.
- Every failure is reproducible by running the single failing gate script.

## Amendments

- 2026-12-21 -- add `macos-build` and `macos-test` for the macOS 15 development
  target, scoped to `MarinerMac/` and `MarinerMacTests/` changes and `--all`.
- 2026-12-22 -- `MarinerTests/` changes select the iOS app gates; local UI
  journey groups are validated, `--all` and CI reject journey narrowing, and
   `scripts/verify/guards.sh` runs harness regression tests.
- 2026-12-24 -- add bounded scheduling, isolated simulator lanes and evidence checks.
- 2026-12-24 -- batch static scans without narrowing their inputs. Regression
  tests cover scan errors, file exclusions and findings across batch boundaries.
