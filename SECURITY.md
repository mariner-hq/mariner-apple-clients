# Security policy

Mariner for Apple platforms is an open-source project. This policy covers the
Apple client in this repository; the Mariner server has its own policy in the
[mariner repository](https://github.com/mariner-hq/mariner/blob/main/SECURITY.md).

## Supported versions

| Version | Supported |
|---|---|
| 0.1.x development snapshots (`main`, unreleased builds) | No formal support; fixes land on `main` |
| Tagged releases | Latest tagged release only, once published |

Only the latest release (or `main` while unpublished) receives security fixes.
Older tags are not patched.

## Reporting a vulnerability

Please use **GitHub private vulnerability reporting** on this repository
(Security -> Advisories -> Report a vulnerability). Do **not** open a public
issue, discussion or pull request for a suspected vulnerability.

Include:

- the affected version/commit, iOS version and device/simulator model;
- a minimal reproduction or proof of concept;
- the impacted boundary (session token handling, Keychain persistence, server
  URL validation, credential leakage, artwork fetching, deep links, ...);
- observed impact and any logs, with tokens, passwords and server addresses
  redacted.

## Response

- **Acknowledge:** within 7 days.
- **Triage:** severity and affected versions within 14 days.
- **Fix/disclosure:** coordinated with the reporter; target 90 days, sooner for
  critical issues. We will credit reporters who want credit.
- **Advisory:** published with affected versions, fixed versions, and
  mitigations.

This is a self-hosted project without a bug bounty. Good-faith research that
follows this policy is welcome; we will not pursue legal action for accidental
impact that stays within the reporter's own deployment and follows
responsible-disclosure norms.

## Scope

In scope:

- the iOS app target (`Mariner/`) and the shared `MarinerKit` package
  (`Packages/MarinerKit/`);
- session and credential handling: bearer tokens, the `mariner_device` token,
  Keychain persistence, sign-out and session expiry;
- transport and privacy defaults: plain-HTTP self-hosted servers, local
  network usage, credential scoping to the configured server host, and
  artwork fetching;
- any future playback, guest-share or watch-together client surfaces.

Out of scope:

- the Mariner server, its web app, container image and bundled ffmpeg
  (report those to the [mariner repository](https://github.com/mariner-hq/mariner/blob/main/SECURITY.md));
- third-party clients, metadata/artwork/subtitle providers, reverse proxies
  and host or network configuration;
- issues that require a compromised device, jailbreak, or physical access;
- missing hardening with no demonstrated impact, and automated-scanner output
  without a reproduction.

## Security-relevant defaults

- Native clients authenticate with `Authorization: Bearer` only; session and
  device tokens live in the device-only Keychain, never in `UserDefaults`.
- Passwords are never persisted. Sign-out clears local credentials first;
  the server logout call is best-effort.
- Credentials are never attached to absolute artwork URLs on other hosts.
- Self-hosted HTTP servers are supported through ATS (`NSAllowsArbitraryLoads`)
  with a local network usage explanation; HTTPS is recommended when a server
  is reachable beyond a trusted LAN.

See the ADRs for the binding rules: ADR-002 (networking boundary) and ADR-003
(session and credentials) in
[`.agents/decisions/`](.agents/decisions/README.md).
