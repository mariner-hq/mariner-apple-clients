---
id: 015
title: "Localization catalogues are generated from one typed JSON source"
status: accepted
area: shared
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-015.sh
  - Packages/MarinerKit/Tests/MarinerKitTests/LocaleTests.swift
---

# ADR-015: Localization catalogues are generated from one typed JSON source

## Rule

1. **One source of truth.** `Packages/MarinerKit/Localization/catalog.json`
   stores every localized string for the six shipped locales (`en`, `fr`,
   `de`, `ar`, `es`, `pt`) in the `AppStrings` nested shape.
2. **Generated Swift.** The six `AppStrings<Locale>.swift` files are generated
   by `scripts/localization/generate.py`; edits are made in `catalog.json`
   and regenerated, never hand-edited.
3. **Compile and parity safety.** The generated files must compile against the
   typed `AppStrings` structs, and every locale must preserve English
   placeholder sequences (`%@`, `%d`, `%f`, `%s`).
4. **Check gate.** `scripts/adr/guards/adr-015.sh` runs
   `python3 scripts/localization/generate.py --check` and fails if generated
   files drift from the JSON source.

## Enforcement

- `scripts/adr/guards/adr-015.sh` -- checks generator output is current and
  the catalogue exists.
- `Packages/MarinerKit/Tests/MarinerKitTests/LocaleTests.swift` -- proves all
  catalogues are complete, non-empty and placeholder-compatible.

## Consequences

- Adding or correcting a string is one JSON edit plus regeneration, not six
  hand-edited Swift files.
- Drift between the source and generated catalogues fails the guards gate.
