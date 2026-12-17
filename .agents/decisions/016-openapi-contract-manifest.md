---
id: 016
title: "Client endpoints and DTO fixtures are verified against a checked-in OpenAPI manifest"
status: accepted
area: shared
date: 2026-12-17
enforced_by:
  - scripts/adr/guards/adr-016.sh
  - Packages/MarinerKit/Tests/MarinerKitTests/ContractTests.swift
---

# ADR-016: Client endpoints and DTO fixtures are verified against a checked-in OpenAPI manifest

## Rule

1. **Single endpoint catalog.** `MarinerEndpoint` in `MarinerKit/API` is the
   single typed source of request paths, templates, methods and pagination
   rules used by `MarinerClient`.
2. **Checked-in contract manifest.** `Fixtures/openapi-used.json` is generated
   from the server OpenAPI spec by
   `scripts/contracts/refresh_openapi_manifest.py` and pins every used
   endpoint's parameters, body and responses plus their transitive schemas,
   including required fields, types, nulls, unions, enums and array items.
   `Fixtures/openapi-dto-fixtures.json` provides projected decoding fixtures.
3. **Contract tests.** `ContractTests` fail when client endpoint samples,
   manifest endpoints or DTO fixtures drift, and decode every manifest DTO
   fixture into its Swift model.
4. **Offline verification.** `--pinned` checks Swift DTOs and fixtures against
   the committed schema slice. Builds never discover another checkout or
   fetch a spec. An explicit `MARINER_OPENAPI_SPEC` requires a valid matching
   file. Run the generator with `--spec PATH --check` to compare and review
   drift, then `--spec PATH` to refresh after reconciling changes.
5. **Upstream evidence.** The scheduled/manual `upstream-contract.yml` job
   compares GitHub main independently and logs the server revision, spec
   digest and any diff. Offline verification does not imply upstream parity.

## Enforcement

- `scripts/adr/guards/adr-016.sh` -- verifies the endpoint catalog, manifest,
  DTO fixtures, refresh script and contract tests exist and stay structurally
  aligned; runs negative mutation probes and `--check` for an explicit spec.
- `Packages/MarinerKit/Tests/MarinerKitTests/ContractTests.swift` -- endpoint
  and decoding contract assertions.

## Consequences

- Server API changes are reconciled through one manifest refresh and fail
  locally before review if the client drifts.
