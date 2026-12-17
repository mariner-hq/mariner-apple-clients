---
name: Pull request
about: Propose a change to Mariner for Apple platforms
---

## Task reference

<!-- Which MAR task (e.g. MAR-042) does this PR implement, if any? If none,
describe the problem you're solving instead. -->

Closes MAR-

## What changed

<!-- A short description of the change and why it's done this way. If this PR
touches a design decision, it should be linked to an ADR entry in
.agents/decisions/README.md or a proposal in this PR's description. -->

## Checklist

- [ ] I read `CONTRIBUTING.md` and the conventions it links to (ADRs in
      `.agents/decisions/README.md`).
- [ ] I read the relevant sections of `docs/architecture.md` before changing
      code it describes.
- [ ] Tests cover the new behavior and edge cases (ADR-004 -- mandatory; ask
      before dropping tests, don't assume).
- [ ] Tests are named descriptively and placed per project convention.
- [ ] `bash scripts/verify.sh --all` passes locally (guards, kit-test,
      ios-build, project-drift).
- [ ] Docs are in sync (ADR-009): architecture-affecting changes updated
      `docs/architecture.md`, harness changes updated `docs/testing.md` and
      `AGENTS.md`.
- [ ] No em dashes were introduced (ADR-009; the guard scans the repository).

<!-- Check the boxes that apply to this PR (leave others unchecked and explain
in the PR body if a checked item isn't obvious): -->

- [ ] **Project structure changed** -- `project.yml` updated and
      `xcodegen generate` run; `Mariner.xcodeproj` committed (ADR-000).
- [ ] **API surface changed** -- new/changed endpoints and DTOs mirror the
      server's [OpenAPI spec](https://github.com/mariner-hq/mariner/blob/main/openapi/spec.json)
      additively; decoding fixtures added.
- [ ] **New dependency added** -- justified in a new ADR, license compatible
      with the dual MIT/Apache-2.0 posture (ADR-007).
- [ ] **New ADR added or changed** -- `python3 scripts/adr/adr.py index --write`
      run, guard/test declared and passing.

## How I verified

<!-- What did you actually run and what did you see? Commands + results. -->

## Screenshots / logs (if applicable)

<!-- Redact tokens, passwords, server addresses and private media titles. -->
