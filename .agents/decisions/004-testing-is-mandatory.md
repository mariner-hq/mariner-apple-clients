---
id: 004
title: "Testing is mandatory"
status: accepted
area: process
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-004.sh
  - Packages/MarinerKit/Tests/MarinerKitTests/NetworkTests.swift
---

# ADR-004: Testing is mandatory

## Rule

1. **Every behavior has a test.** New endpoints, model decoders, session/state
   transitions, error mappings and pure derivations ship with Swift Testing
   tests under `Packages/MarinerKit/Tests/MarinerKitTests/`. App-level logic
   that can move to `MarinerKit` should move there to be testable without a
   simulator.
2. **Swift Testing only.** Use `import Testing`, `@Suite`, `@Test`, `#expect`
   and `#require`. No XCTest in new tests unless a capability genuinely
   requires it.
3. **Stub the network at `URLProtocol`.** `MockURLProtocol` is process-global;
   every suite that installs a handler lives under the single serialized
   `Network` suite. Reset handlers with `defer` and record requests with
   `RequestBox`.
4. **Test behavior, not implementation.** Assert requests, decoded values,
   error meaning and state transitions through public APIs; avoid snapshotting
   layout or internal state shapes.
5. **No disabled or focused tests.** No `.disabled`, `.skip`, or
   `.serialized`-bypassing leaks in committed tests; remove skipped tests or
   open an issue explaining the blocker.
6. **Gates are mandatory before done.** `kit-test` (Swift Testing) and
   `ios-build` (simulator compile) are required for any kit/app change; see
   ADR-008 and `scripts/verify.sh`.

## Enforcement

- `scripts/adr/guards/adr-004.sh` -- checks the test target exists, tests use
  Swift Testing, no skipped/disabled markers, and each source module area has
  test coverage.
- `scripts/verify/kit-test.sh` -- runs the suite with Xcode's Swift toolchain.

## Consequences

- Logic regressions fail locally in milliseconds (`swift test --package-path
  Packages/MarinerKit`), before a simulator build.
- UI-only behavior is still verified with a simulator build and a manual smoke
  pass; playback and streaming need their own integration tests when added.
