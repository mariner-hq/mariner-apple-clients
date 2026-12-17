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
   endpoint and DTO field. `Fixtures/openapi-dto-fixtures.json` provides one
   decoding fixture per manifest DTO.
3. **Contract tests.** `ContractTests` fail when client endpoint samples,
   manifest endpoints or DTO fixtures drift, and decode every manifest DTO
   fixture into its Swift model.
4. **Offline verification.** Builds and tests must not depend on a sibling
   server checkout; refreshing the manifest is an explicit local/CI step with
   `MARINER_OPENAPI_SPEC` or the default server spec path.

## Enforcement

- `scripts/adr/guards/adr-016.sh` -- verifies the endpoint catalog, manifest,
  DTO fixtures, refresh script and contract tests exist and stay structurally
  aligned; runs `--check` when a server spec is available.
- `Packages/MarinerKit/Tests/MarinerKitTests/ContractTests.swift` -- endpoint
  and decoding contract assertions.

## Consequences

- Server API changes are reconciled through one manifest refresh and fail
  locally before review if the client drifts.
