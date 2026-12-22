---
id: 004
title: "Testing is mandatory"
status: accepted
area: process
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-004.sh
  - Packages/MarinerKit/Tests/MarinerKitTests/NetworkClientTests.swift
---

# ADR-004: Testing is mandatory

## Rule

1. **Every behavior has a test.** New endpoints, model decoders, session/state
   transitions, error mappings and pure derivations ship with Swift Testing
   tests under `Packages/MarinerKit/Tests/MarinerKitTests/`. App-level logic
   that can move to `MarinerKit` should move there to be testable without a
   simulator; remaining iOS-only logic and view rendering smoke tests live
   under `MarinerTests/` using Swift Testing.
2. **Swift Testing only.** Use `import Testing`, `@Suite`, `@Test`, `#expect`
   and `#require`. Only `MarinerUITests/` may use XCTest for native
   XCUIApplication automation and accessibility audits. Exercise the real
   app on a fresh simulator against a per-run loopback fixture; never use
   real accounts, production secrets or an app-side authentication bypass.
3. **Stub the network per session.** Each network test creates a `StubSession`
   owning its own handler and per-session registry token; `MockURLProtocol`
   routes requests by that session header so independent suites can run in
   parallel. Do not use a process-global handler or a serialized parent suite.
   Record requests with `RequestBox`/`RequestLog` and unregister through the
   session lifetime.
4. **Test behavior, not implementation.** Assert requests, decoded values,
   error meaning and state transitions through public APIs; avoid snapshotting
   layout or internal state shapes.
5. **No disabled or focused tests.** No `.disabled`, `.skip`, or `.only`
   markers in committed tests; remove skipped tests or open an issue
   explaining the blocker.
6. **Gates are mandatory before done.** `kit-test`, `coverage`, `ios-build`,
   `ios-test` (simulator Swift Testing), `ui-test` and `release-build` are required for
   app changes; see ADR-008 and `scripts/verify.sh`.
7. **Measured coverage floor.** MarinerKit line coverage must stay at or above
   90% as measured by `scripts/verify/coverage.sh` using `swift test
   --enable-code-coverage` and `llvm-cov`; the gate fails below the floor.
   The comparison uses raw TOTAL line and missed-line counts, never the
   rounded percentage; missing or duplicate TOTAL rows, zero or invalid
   denominators and malformed evidence fail closed.
   `MARINER_MIN_LINE_COVERAGE` may only raise the floor between 90 and 100.
   No source exclusions or denominator changes are allowed.

## Enforcement

- `scripts/adr/guards/adr-004.sh` -- checks the test target exists, tests use
  Swift Testing, no skipped/disabled markers, each source module area has
  test coverage, the 90% floor and denominator stay enforced, and the coverage
  gate regression tests are wired into `guards`.
- `scripts/verify/kit-test.sh` -- runs the kit suite with Xcode's Swift toolchain.
- `scripts/verify/ios-test.sh` -- runs `MarinerTests` on an available iPhone simulator with warnings as failures.
- `scripts/verify/ui-test.sh` -- runs the isolated XCUITest session and checks the fixture lifecycle.
- `scripts/verify/coverage.sh` -- runs the kit suite with code coverage and enforces the 90% line coverage minimum.
- `scripts/verify/test_coverage_harness.py` -- run by `scripts/verify/guards.sh`;
  proves the coverage gate rejects below-90 and rounded-boundary raw counts,
  invalid zero or out-of-range denominators, missing, duplicate or malformed
  TOTAL evidence, failed tools, and overrides that try to lower the floor.

## Amendments

- 2026-12-22 -- the skip-marker guard allows the player transport call
  `.skip(by:)` while still rejecting disabled, skipped, focused or only test
  markers.
- 2026-12-22 -- raised the MarinerKit line coverage floor from 85% to 90% with
  no source exclusions or denominator changes and added deterministic coverage
  gate regression tests.
- 2026-12-22 -- the coverage gate compares raw TOTAL line and missed counts
  against the exact threshold and rejects invalid counts, missing or duplicate
  TOTAL rows and malformed evidence.

## Consequences

- Logic regressions fail locally in milliseconds (`swift test --package-path
  Packages/MarinerKit`), before a simulator build.
- Remaining SwiftUI rendering smoke tests run in the simulator test target;
  playback and streaming still need physical-device manual checks where no
  host-side fake can cover AVFoundation output.
