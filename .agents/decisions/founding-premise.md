---
id: premise
title: "Mariner for Apple platforms is pre-1.0: quality, architecture and no breaking changes"
status: accepted
area: process
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/premise.sh
---

# ADR-premise: Mariner for Apple platforms is pre-1.0: quality, architecture and no breaking changes

## Rule

Governing premise, read before every other ADR. The Apple client is
**pre-1.0**: installs are real, the server contract is shared, and the project
has not reached v1 yet.

Consequences:

- **No breaking changes between releases.** Existing sign-in flows, server
  URLs, saved sessions in Keychain, and supported server contract versions
  keep working. Extend additively; a breaking change needs a versioned
  migration path. The server API is owned by another repository -- this client
  adapts to it, never the reverse.
- **Existing data is preserved.** Keychain sessions restore forward; no
  password is ever stored, and a client update never signs a viewer out
  needlessly or loses a cached server address.
- **Every line of code is judged on code quality and architecture above
  all.** Compatibility is a requirement, not a hack: when a clean design and a
  compatibility constraint disagree, design an additive, versioned path instead
  of breaking users.
- **Pre-1.0 is not permission to cut corners.** It is the stage of the
  product, not a license to break the public surface or the honest UX bar
  (design principles in the server repository's `designs/design-system.md`).

## Enforcement

- `scripts/adr/guards/premise.sh`: asserts this decision states the pre-1.0
  and no-breaking-changes posture and remains registered.
