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
   and can be run alone: `guards`, `kit-test`, `ios-build`,
   `project-drift`.
3. **Scopes.** Changes under `Packages/MarinerKit/` require `kit-test`;
   changes under `Mariner/` require `ios-build`; changes to `project.yml` or
   `Mariner.xcodeproj/` require `project-drift`; docs/infra-only changes still
   run `guards`. Guards always run.
4. **A task is not done until applicable gates pass.** Never mark work complete
   with a failing gate; do not disable checks to silence warnings -- fix the
   violation. Warnings in app builds fail `ios-build`.
5. **`--all` is the release gate.** It runs guards, kit tests, the simulator
   build and project drift. Full test/UI smoke on a simulator and device
   provisioning stay manual release checks documented in `docs/testing.md`.

## Enforcement

- `scripts/adr/guards/adr-008.sh` -- verifies `scripts/verify.sh`, its gate
  files and executable bits, and that all gate names are wired.
- `scripts/verify/guards.sh` -- runs ADR format/index/guard checks.

## Consequences

- Fast feedback for kit-only changes (seconds) and app-only changes (one
  `xcodebuild`), while docs edits stay instant.
- Every failure is reproducible by running the single failing gate script.
