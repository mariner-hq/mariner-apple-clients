---
name: Feature request
about: Suggest a feature for Mariner for Apple platforms
title: ''
labels: enhancement
assignees: ''
---

## Problem

<!-- What can't you do today? Describe the user story, not the implementation.
Mariner is a self-hosted media server client -- who is this for, and what are
they trying to do? -->

## Proposed solution

<!-- How might Mariner address this? Sketches welcome. -->

## Design implications

<!-- Check the ones that apply -- these determine whether this needs an ADR
proposal (see CONTRIBUTING.md -> "The design-decision (ADR) process") before
implementation can start: -->

- [ ] **New shared module or package boundary** -- record it in an ADR
      under `.agents/decisions/` with an executable guard or test
- [ ] **New external dependency** -- must be justified by an ADR; Apple
      frameworks are preferred and licenses must be compatible with the dual
      MIT/Apache-2.0 posture
- [ ] **New server contract surface** -- verify against the server's
      [OpenAPI spec](https://github.com/mariner-hq/mariner/blob/main/openapi/spec.json);
      the server is a separate repository
- [ ] **Design/theme change** -- must follow `MarinerPalette` tokens and the
      server design system; no raw colour literals in views
- [ ] **New platform target (macOS/tvOS)** -- platform shell plus reuse of
      `MarinerKit`; keep navigation idiomatic to the platform

## Related task

<!-- Does this map to a pending issue in the project tracker, or should it be
filed there? -->
