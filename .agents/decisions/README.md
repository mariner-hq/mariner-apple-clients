# Architecture decisions (ADR series)

Read the founding premise first, then ADR-009 (*Documentation and ADR discipline*), then the ADRs whose **Area** matches the task, plus any ADR named in the task description. ADRs with `status: policy` are binding judgment rules but are not machine-enforced.

The table below is generated from the ADRs' front-matter by `python3 scripts/adr/adr.py index --write`; never edit it by hand.

| ADR | Title | Area | Status | Enforcement |
|---|---|---|---|---|
| [founding premise](founding-premise.md) | Mariner for Apple platforms is pre-1.0: quality, architecture and no breaking changes | process | accepted | `premise.sh` |
| [ADR-000](000-toolchain-and-project-generation.md) | Toolchain and project generation | process | accepted | `adr-000.sh` |
| [ADR-001](001-repo-and-platform-strategy.md) | One repository, shared MarinerKit core, per-platform app targets | shared | accepted | `adr-001.sh` |
| [ADR-002](002-networking-boundary-and-api-contract.md) | Networking boundary and API contract | shared | accepted | `adr-002.sh`, `NetworkClientTests.swift`, `LegacyResponseTransportTests.swift`, `APIErrorPresentationTests.swift` |
| [ADR-003](003-session-and-credentials.md) | Session and credentials live in one store, secrets only in Keychain | shared | accepted | `adr-003.sh`, `NetworkClientTests.swift` |
| [ADR-004](004-testing-is-mandatory.md) | Testing is mandatory | process | accepted | `adr-004.sh`, `NetworkClientTests.swift` |
| [ADR-005](005-design-system-tokens.md) | Design system tokens are the only source of colour | ui | accepted | `adr-005.sh`, `PaletteTests.swift` |
| [ADR-006](006-code-organisation-and-swift-safety.md) | Code organisation and Swift safety | process | accepted | `adr-006.sh` |
| [ADR-007](007-dependencies-require-justification.md) | Dependencies require justification | process | accepted | `adr-007.sh` |
| [ADR-008](008-verification-is-change-scoped.md) | Verification is change-scoped and gates are independently runnable | process | accepted | `adr-008.sh`, `guards.sh` |
| [ADR-009](009-documentation-and-adr-discipline.md) | Documentation and ADR discipline | docs | accepted | `adr-009.sh` |
| [ADR-010](010-accessibility-and-platform-idioms.md) | Accessibility and native platform idioms | ui | policy | policy (not machine-enforced) |
| [ADR-011](011-accessible-typography-and-motion.md) | Accessible typography, touch targets and motion | ui | accepted | `adr-011.sh` |
| [ADR-012](012-offline-downloads-isolation.md) | Offline copies are account-scoped, protected and retained across sign-out | shared | accepted | `adr-012.sh`, `DownloadsTests.swift`, `SessionOfflineRetentionTests.swift` |
| [ADR-013](013-view-coordination-and-stores.md) | Feature views coordinate; stores and feature models own async work | shared | accepted | `adr-013.sh` |
| [ADR-014](014-release-privacy-and-build-gates.md) | Release privacy manifest, localized system strings and release build gate | release | accepted | `adr-014.sh`, `release-build.sh` |
| [ADR-015](015-generated-localization-catalogues.md) | Localization catalogues are generated from one typed JSON source | shared | accepted | `adr-015.sh`, `LocaleTests.swift` |
| [ADR-016](016-openapi-contract-manifest.md) | Client endpoints and DTO fixtures are verified against a checked-in OpenAPI manifest | shared | accepted | `adr-016.sh`, `ContractTests.swift` |
| [ADR-017](017-macos-mariner-mac-target-and-gates.md) | macOS MarinerMac development target, resources and verification gates | process | accepted | `adr-017.sh`, `MacResourceTests.swift` |
