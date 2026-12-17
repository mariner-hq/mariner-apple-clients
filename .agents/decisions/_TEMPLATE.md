---
id: 999
title: "Short imperative title"
status: accepted
area: shared
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-999.sh
---

# ADR-999: Short imperative title

## Rule

1. The decision, as imperative, testable statements.
2. Keep this section under ~25 lines. Move rationale and examples to the doc
   that owns them (`docs/architecture.md` or a feature doc) and link it.

## Enforcement

- `scripts/adr/guards/adr-999.sh` -- the static check that proves the rule.
- Or `Packages/MarinerKit/Tests/...` -- the test that proves it.

## Consequences

- What this makes easy, hard, or deliberately impossible.
- Explicit exceptions, if any.

## Amendments

- 2026-12-17 -- one line per change; never rewrite history in place.
