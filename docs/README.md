# Mariner for Apple platforms engineering documentation

This tree documents the Apple client's internals, tests and verification
harness. User-facing guides live in
[mariner-docs](https://github.com/mariner-hq/mariner-docs): installation,
configuration, remote access, features, API reference, and roadmap.

## Start here

| Doc | Covers |
|---|---|
| [Architecture](architecture.md) | Layers, shared package boundary, server contract, artwork, design tokens |
| [Testing](testing.md) | Swift Testing, ADR guards, verify gates, simulator smoke checks |

## API contract

The server contract lives in the
[mariner repository](https://github.com/mariner-hq/mariner) on GitHub. Its OpenAPI
document is [`openapi/spec.json`](https://github.com/mariner-hq/mariner/blob/main/openapi/spec.json).
The client's `MarinerKit/Models` mirror the shapes it consumes.

## Decisions and local planning

Architecture decisions live in
[`.agents/decisions/`](../.agents/decisions/README.md). Agent rules live in
[`AGENTS.md`](../AGENTS.md). Contribution rules live in
[`CONTRIBUTING.md`](../CONTRIBUTING.md).

## Keeping this tree useful

- Keep `architecture.md` in sync with layers, the server contract, session or
  design-token changes.
- Update `testing.md` when gates, guards or test patterns change.
- Do not append feature history to `architecture.md`; put user-facing feature
  prose in the main `README.md` or `mariner-docs`.
