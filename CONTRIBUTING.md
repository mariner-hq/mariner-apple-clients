# Contributing to Mariner

First off: thank you for considering a contribution. Mariner is a
single-maintainer project that is deliberately opening its doors to
outside contributions for the first time. The guardrails below exist so
that the first external PR lands as smoothly as the hundredth -- they are
the same rules the maintainer follows, written down.

Two things to know before you start:

- **This is a long-term project.** Mariner is built like it will be
  maintained for decades. Reviews will ask "will this still make sense
  in three years?" as often as "does this compile?"
- **Every convention here is real.** This file references existing ADRs
  in [`.agents/decisions/README.md`](.agents/decisions/README.md) by name -- it does not
  restate them. If a rule below links to an ADR, the ADR is the source of
  truth and the rule's intent comes from there.

---

## Table of contents

1. [Before your first PR](#before-your-first-pr)
2. [Licensing](#licensing)
3. [The design-decision (ADR) process](#the-design-decision-adr-process)
4. [Code conventions](#code-conventions)
5. [Tests are mandatory](#tests-are-mandatory)
6. [Documentation must stay in sync](#documentation-must-stay-in-sync)
7. [The server contract](#the-server-contract)
8. [Verifying your work](#verifying-your-work)
9. [Submitting a pull request](#submitting-a-pull-request)

---

## Before your first PR

For physical iOS devices, use [local device signing](docs/testing.md#local-device-signing)
to keep your team ID out of the generated Xcode project. The macOS 15
`MarinerMac` v1-RC development candidate needs no team: it signs ad hoc locally
and runs in App Sandbox. It is for local testing, not a distribution-signed or
notarized release (ADR-017).

1. **Read the task queue** -- the project tracker tracks every task by its
   tracker ID. If your change maps to a pending task, say so in the PR; if it
   doesn't, that's fine -- just describe the problem you're solving.
2. **Read the architecture decision records** --
   [`.agents/decisions/README.md`](.agents/decisions/README.md). These are binding.
   A PR that contradicts an ADR will be sent back.
3. **Read the living codebase state** -- `.agents/context.md` (if present)
   describes what currently exists, what is deferred, and known gotchas.
4. **Read `docs/architecture.md`** if your change touches networking,
   session/credential handling, design tokens, the shared package boundary or
   the harness. It describes the current state you're building on.
5. **Read the OpenAPI contract** for the endpoints you touch:
   [mariner `openapi/spec.json`](https://github.com/mariner-hq/mariner/blob/main/openapi/spec.json).
   This repository adapts to the server contract, never the reverse.

## Licensing

Mariner is **dual-licensed MIT / Apache-2.0**:
[`LICENSE-MIT`](LICENSE-MIT) and [`LICENSE-APACHE`](LICENSE-APACHE) both
live at the repo root.

- **There is no Contributor License Agreement (CLA).** You keep the
  copyright to your contribution and license it to the project under the
  same dual MIT/Apache-2.0 terms. This is a deliberate decision -- a CLA
  is a meaningfully more friction-heavy posture and would only be
  adopted via a deliberate, documented decision.
- By submitting a pull request, you agree that your contribution is
  licensed under the same MIT/Apache-2.0 dual license.

### Dependencies and licenses

The Apple apps use Apple frameworks only (SwiftUI, Observation, Foundation,
Security, AVFoundation, ...). Third-party Swift packages are **not** used
today; ADR-007 requires an ADR, a license review and a guard allowlist update
before adding one. A proposal to add a GPL-licensed dependency, or to vendor
third-party binaries, is a rejected pattern under the dual MIT/Apache-2.0
posture.

## The design-decision (ADR) process

Small changes don't need an ADR -- implement them directly. But if your
change is architecturally significant (new shared module, new package
boundary, new external dependency, a change to networking, session storage,
design tokens, verification gates, or a new platform target), it needs a
written decision **before** the code:

1. **Draft a proposal.** Follow the format of the existing records in
   [`.agents/decisions/README.md`](.agents/decisions/README.md) (number, title, one or
   two sentences of rationale, key consequences). Propose it in the
   issue or PR before writing the implementation.
2. **Wait for agreement.** A single-maintainer project keeps decision
   power with the maintainer -- there is no governance committee. The
   maintainer will either accept, counter-propose, or reject.
3. **Land the ADR with the code.** Once agreed, add the ADR file with its
   front-matter (`id`, `title`, `status`, `area`, `date`, `enforced_by`),
   write the rule under `## Rule`, and add the executable guard or test that
   proves it. A rule that cannot be mechanically checked must be marked
   `status: policy` with `enforced_by: []`. Then run
   `python3 scripts/adr/adr.py index --write` to regenerate
   `.agents/decisions/README.md`, never edit that table by hand. The
   implementation must follow the ADR; it is binding for everyone, including
   the maintainer.

## Code conventions

The full conventions live in [`AGENTS.md`](AGENTS.md); the ones a
contributor will hit in their first PR are:

- **Shared core, per-platform app targets (ADR-001).** Platform-independent
  code lives in `Packages/MarinerKit` and compiles for iOS, macOS and tvOS.
  The iOS app lives in `Mariner/`, the macOS 15 development app lives in
  `MarinerMac/`, and both consume `MarinerKit`; platform shells stay native
  to each platform.
- **macOS v1-RC development candidate (ADR-017).** `MarinerMac` is a locally
  ad hoc signed macOS 15 development release candidate for Nour testing, with
  no team or secrets in the project and no distribution signing or
  notarization. Its full native scope covers the sidebar/toolbar shell and menu
  commands, sign-in, Home and artwork, browse/search with recursive filters
  and sorting, details and favorites, integrated solo playback, downloads and
  offline recovery, collections and smart playlists, watch parties,
  genres/people/Activity, onboarding and Help replay, account and Settings,
  themes, six locales with RTL and Easy Reading. It runs in App Sandbox with
  the network client entitlement and ships the shared Port Light, macOS
  AppIcon, privacy manifest and six localized system prompts. Automated
  coverage lives in `MarinerMacTests`; remaining manual and hardware checks
  are in `docs/testing.md`.
- **One networking boundary (ADR-002).** `MarinerKit/API/MarinerClient.swift`
  is the only code that builds URLs, calls `URLSession` or attaches auth
  headers. Views and stores call typed async endpoints; errors map to
  `MarinerError` with plain-language text.
- **Credentials stay in Keychain (ADR-003).** Session and device tokens are
  persisted through `SessionPersistence` in the device-only Keychain.
  Passwords are never persisted. `UserDefaults`/`@AppStorage` hold only
  non-secret UI state such as the last server address.
- **Swift 6 strict concurrency.** No `try!`, `as!`, `fatalError(`,
  `unsafeBitCast` or `print(` in production code; no force unwraps outside
  tests. Use typed errors and `#require` in tests.
- **Design tokens only (ADR-005).** Components consume `MarinerPalette`
  semantic names; raw colour literals belong only in `MarinerPalette.swift`.
- **Code organisation (ADR-006).** Feature folders under
  `Mariner/Features/<Feature>/`; views coordinate, `@Observable @MainActor`
  stores own async state; file names are PascalCase matching the primary
  type; no `Utils`/`Helpers`/`Common` modules. Production Swift files stay
  under ~800 lines.
- **No em dashes (ADR-009).** Do not use the em dash character (U+2014) or
  its HTML entity anywhere in code, comments, docs, scripts or commit-facing
  text. Use commas, colons, parentheses or `--` instead. A guard scans the
  whole repository.
- **Anti-fabrication rule.** Never invent a value (API shape, DTO field,
  error code, header or behavior) and present it as verified. If you cannot
  find it in the server spec/source or docs, write
  `// NOT FOUND; needs human confirmation` and ask, rather than guessing.

## Tests are mandatory

**ADR-004:** write solid test cases for all happy flows and edge cases,
with proper descriptive titles -- even when a task doesn't explicitly
mention testing. A PR with meaningful new behavior and no tests will be
sent back. (If you believe tests genuinely aren't needed, ask first --
permission is granted rarely.)

Test placement follows the code:

- Shared logic tests live in `Packages/MarinerKit/Tests/MarinerKitTests`
  using Swift Testing (`import Testing`, `@Suite`, `@Test`, `#expect`,
  `#require`). No XCTest unless an ADR allows it.
- Network tests stub `URLProtocol` through `MockURLProtocol`; the stub is
  process-global, so all tests that install a handler live inside the single
  serialized `Network` suite. Reset handlers with `defer`.
- Every new client method, DTO decoder, session transition and error mapping
  ships with tests. Keep app logic in Swift Testing; only native UI automation
  under `MarinerUITests/` uses XCTest (ADR-004). `MarinerMacTests` is a hosted
  Swift Testing target covering packaged resources, macOS models and stores,
  rendering and hosted journeys. See `docs/testing.md` for simulator/macOS
  flows and the remaining manual and hardware checks.

## Documentation must stay in sync

**ADR-009:** documentation is not an afterthought -- every completed task must
leave all documentation points updated. In practice:

- **`docs/architecture.md`** is the system's stable-shape reference. If your
  change touches networking, session/credentials, design tokens, package
  boundaries or the server contract, update the corresponding section. Do not
  append feature recaps to it.
- **`docs/testing.md`** documents the harness, gates and test strategy.
- **`README.md`** is the warm, user-facing entry point. Keep engineering detail
  out of it when `docs/` or `AGENTS.md` already owns it.
- **`CHANGELOG.md`** records notable user-facing changes under Unreleased, and
  `docs/release.md` owns release distribution steps and validation boundaries.
- **User-facing documentation** (install guides, feature guides, API guide,
  roadmap) lives in the separate
  [`mariner-docs`](https://github.com/mariner-hq/mariner-docs) repository.
- **In-code comments** stay short and to the point; other brands and
  services are mentioned in docs (`.md` files), not in code comments,
  unless truly needed.

## The server contract

The Mariner server is a separate repository:
[`mariner-hq/mariner`](https://github.com/mariner-hq/mariner). Its API is
documented in [`openapi/spec.json`](https://github.com/mariner-hq/mariner/blob/main/openapi/spec.json)
and must stay additive within `/api/v1`.

- Swift DTOs mirror the server shapes (`convertFromSnakeCase`, unread fields
  omitted deliberately). Never change the client to depend on a server field
  that does not exist; verify against the spec/source or ask.
- A server API change that affects this client updates the mirroring models
  and their decoding fixture tests in the same PR.
- Self-hosted servers commonly run plain HTTP on a LAN; the app supports that
  through ATS. Credentials stay scoped to the configured server host.

## Verifying your work

Run this before opening a PR -- the applicable gates are required in review:

```bash
bash scripts/verify.sh          # change-scoped, runs applicable gates
bash scripts/verify.sh --all    # every gate (release / cross-cutting changes)
MARINER_UI_LANES=1 bash scripts/verify.sh --all --serial  # diagnose concurrency issues
bash scripts/verify.sh --only=kit-test
bash scripts/verify.sh --only=macos-build
bash scripts/verify.sh --list --scope=app
bash scripts/verify.sh --list --scope=mac
```

Use one scheduler per checkout. It runs Kit tests and coverage separately
from simulator tests to avoid timing failures under load. `--jobs=2` caps
concurrent gates; it does not set the number of UI simulator lanes.
On larger Macs the scheduler can overlap macOS hosted tests with UI
journeys. Keep the desktop unlocked throughout verification.

The gates are separate scripts you can run alone:

- `scripts/verify/guards.sh` -- ADR format/index/enforcement checks plus all
  static guards (always runs).
- `scripts/verify/kit-test.sh` -- Swift Testing suite for `MarinerKit`; full
  output is kept in the outer log and a zero-test or failed summary fails the
  gate.
- `scripts/verify/ios-build.sh` -- iOS simulator build; compiler warnings fail
  the gate.
- `scripts/verify/ios-test.sh` -- `MarinerTests` on a disposable iPhone
  simulator; compiler warnings fail the gate and `** TEST SUCCEEDED **` plus a
  nonzero passing Swift Testing summary are required.
- `scripts/verify/ui-test.sh` -- isolated XCUITest journeys, locally generated
  AVFoundation playback media (macOS 26+), populated screen captures
  and accessibility audits. To run related journeys together locally, use
  `MARINER_UI_TESTS=testSignInRotationPreservesInputAndKeyboard,testSearchFailureAndRetry bash scripts/verify/ui-test.sh`.
  Leave selectors unset for CI and full verification. See `docs/testing.md`
  for local artwork and iPad runs.
- `scripts/verify/coverage.sh` -- MarinerKit line coverage via `llvm-cov`; the
  gate fails below the 90% floor with no source exclusions or denominator
  changes, and `MARINER_MIN_LINE_COVERAGE` may only raise the floor.
- `scripts/verify/release-build.sh` -- Release generic iOS device build;
  compiler warnings fail the gate.
- `scripts/verify/macos-build.sh` -- macOS 15 Debug build, ad hoc local
  signature and sandbox entitlement checks; compiler warnings fail the gate.
- `scripts/verify/macos-test.sh` -- hosted `MarinerMacTests` Swift Testing
  suite on macOS covering packaged resources, models and stores, rendering and
  hosted journeys. Local build products use Xcode DerivedData outside the
  checkout. Compiler warnings fail the gate and `** TEST SUCCEEDED **`
  plus a nonzero passing Swift Testing summary are required. Manual and
  hardware validation for the v1-RC candidate is listed in `docs/testing.md`.
- `scripts/verify/project-drift.sh` -- regenerates `Mariner.xcodeproj` from
  `project.yml` and fails on drift.

See [`docs/testing.md`](docs/testing.md) for the full gate/scope table, ADR
guards and simulator/macOS smoke steps. Never disable a check or suppress a
warning to go green -- fix the violation.

For a second opinion against the conventions, the maintainer also runs
a convention review pass. If you have access to one, run it too; it
reviews your diff strictly against AGENTS.md and the ADRs.

## Submitting a pull request

1. Use the [pull request template](.github/PULL_REQUEST_TEMPLATE.md).
2. Reference the tracker ID if one exists.
3. Keep PRs focused: one logical change per PR, with tests and docs in
   the same PR.
4. Check the appropriate boxes in the template -- if you're unsure
   whether a checklist item applies, leave it unchecked and say so.
5. Be patient and gracious in review. The maintainer reviews every
   change against the full ADR list; "no" on a design point is about the
   architecture, not about you.

---

*Built by one mariner, for the rest of us -- and now, if you're reading this, by you too. Thank you.*
