---
id: 009
title: "Documentation and ADR discipline"
status: accepted
area: docs
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-009.sh
---

# ADR-009: Documentation and ADR discipline

## Rule

1. **ADRs are the decision record.** Every architectural rule lives under
   `.agents/decisions/NNN-kebab-title.md` with YAML front-matter (`id`, `title`,
   `status`, `area`, `date`, `enforced_by`) and `## Rule` / `## Enforcement`
   sections. Keep each under 90 lines; rationale belongs in
   `docs/architecture.md`.
2. **The index is generated.** Never hand-edit `.agents/decisions/README.md`;
   regenerate with `python3 scripts/adr/adr.py index --write`.
3. **Enforcement is real.** Every accepted ADR names at least one existing
   gate (executable guard or test-backed gate). A rule that cannot be
   mechanically checked is `status: policy` with `enforced_by: []` and an
   explicit note in `## Enforcement`. No placeholder guards.
4. **Docs stay in sync.** `docs/architecture.md` describes the current
   structure, contract and test strategy; `docs/testing.md` documents the
   harness; `README.md` is the entry point. A behavior or architecture change
   updates the owning doc in the same change.
5. **Anti-fabrication.** Never invent a server endpoint, DTO field, error code,
   ffmpeg flag or API behavior and present it as verified. Read the server
   source and [OpenAPI spec](https://github.com/mariner-hq/mariner/blob/main/openapi/spec.json)
   in the [mariner repository](https://github.com/mariner-hq/mariner) or ask;
   record `// NOT FOUND; needs human confirmation` when blocked.
6. **No em dashes.** Do not use U+2014 or its HTML/numeric entity forms
   anywhere in the repository: code, comments, docs, ADRs, scripts, templates
   or commit-facing text. Use commas, colons, parentheses or `--` instead.
   Binary assets are skipped.

## Enforcement

- `scripts/adr/guards/adr-009.sh` -- verifies ADR index currency, required docs
  presence, links from `README.md`/`AGENTS.md` to the decision index, and scans
  the working tree for em dashes (U+2014 and its entity forms), failing with
  file and line numbers.
- `python3 scripts/adr/adr.py check` -- front-matter, H1, Rule/Enforcement,
  line budget and enforcement-target existence.

## Consequences

- Decisions are reviewable, enforced, and discoverable from the generated
  index; stale docs fail the guard gate rather than drifting silently.
- Prose stays consistent with the server repository's plain punctuation style;
  editors that auto-replace `--` with an em dash fail the guard with the exact
  offending line.
