# Mariner iOS release runbook

This runbook covers the iOS `Mariner` app. The macOS 15 `MarinerMac` target is
an ad hoc signed development build for M1 (ADR-017), not an iOS distribution
artifact; macOS signing, notarization and release packaging remain separate
work.

## Reproduce verification

Use a clean checkout of the candidate SHA, full Xcode with an available iPhone
simulator, Python 3.9+ and XcodeGen. Select the intended Xcode with
`DEVELOPER_DIR` if there is more than one installation. Run from the repo root:

```sh
xcodebuild -version
xcodegen --version
bash scripts/verify.sh --all
python3 -B scripts/release/test_release.py
python3 scripts/release/release.py unsigned
```

The [verification workflow](../.github/workflows/verify.yml) pins Xcode 27.3
(27C47), matching the local toolchain and the `Xcode_27.3.app` alias on
[GitHub's xcode-27 image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)
version `20261216.0451.1`. That image lists it as a release candidate. Confirm
Apple accepts the build before distribution. The runner image can roll; a
missing alias or changed build fails verification. XcodeGen 2.49.1 matches
local project generation. CI verifies `xcodegen.zip` against the
[release SHA-256](https://api.github.com/repos/yonaskolb/XcodeGen/releases/tags/2.49.1).
When refreshing pins, check the image inventory, download digest, extracted
tool version, project drift, full gates and archive before merging.

The unsigned command creates a new `.build/release/unsigned-*/Mariner.xcarchive`
and sibling `archive.xcresult`. It checks device metadata, bundle identity,
version consistency, privacy reasons, six localized network prompts, arm64
and matching executable/dSYM UUIDs. This archive is for inspection only.
CI requests 14 days of retention for verification logs and test/archive
result bundles, including on failure when available. Download and unzip the
artifact, then open `.xcresult` bundles in Xcode. Review diagnostics for
private data before sharing. Signed archives and credentials do not belong in CI.

## Prepare a candidate

1. In `project.yml`, set `MARKETING_VERSION` to the intended public version
   and `CURRENT_PROJECT_VERSION` to a new increasing integer. Check App Store
   Connect for already used builds, including internal tests. Regenerate with
   `xcodegen generate`, review and commit both project representations, and
   run the commands above. Keep `com.marinerhq.mariner` and the existing team
   for Keychain continuity. Record the SHA, version, build and tool versions.
2. Verify the app record, agreements, authorized Xcode account, team, signing
   identities/private keys in Keychain and matching local provisioning profiles.
   The project uses automatic signing. The commands do not request provisioning
   updates. Resolve missing profiles with the team before retrying. Keep
   credentials, profiles, signing settings and export products out of git.
3. Review the privacy report, App Store disclosures, encryption declaration,
   LAN prompt, HTTP/ATS justification, background audio and review access to
   a working test server. Confirm the intended internal tester groups and
   automatic distribution settings before upload.

## Explicit local commands

Set `TEAM_ID` locally to the existing ten-character Apple team ID. Execute
each step deliberately. Stop on any failure.

```sh
python3 scripts/release/release.py signed --team "$TEAM_ID"
```

Set `ARCHIVE` to the exact validated signed `.xcarchive` path printed above.
Check the version/build in Organizer. Preserve the signed archive including
dSYMs with the release record in restricted storage for the supported lifetime
of the build. To export a local App Store Connect IPA:

```sh
python3 scripts/release/release.py export --team "$TEAM_ID" "$ARCHIVE"
```

Find the IPA under the printed output directory's `export/`. The following
separate command re-exports from the **signed archive** and sends it to Apple
for **internal TestFlight only**. It does not use the local IPA. Xcode's build
renumbering is disabled. Internal-only builds cannot be promoted externally
or to the App Store; use a new build and separate reviewed distribution process.

```sh
python3 scripts/release/release.py testflight --team "$TEAM_ID" "$ARCHIVE" --confirm-upload
```

Check processing, warnings, compliance and group availability in App Store
Connect before announcing a build. On ambiguous upload failure check server
status and build history before retrying. No workflow submits for App Review.

## Physical device sign-off

Record model, OS, server revision, account type, network, candidate build,
tester, date, pass/fail and redacted evidence for each row. Block release on
unexplained crashes, data loss, isolation failures or missing coverage.

| Hardware | Required checks |
|---|---|
| iPhone on iOS 18 and iPad on iPadOS 18 | Upgrade from previous signed build without deleting it. Verify saved server, Keychain restore, preferences, downloads, relaunch, session expiry, account switch and sign-out purge. |
| Current stable iPhone, Wi-Fi and cellular | Fresh install, LAN deny/allow, HTTP warning and HTTPS, direct play and adaptive HLS with authenticated segments, redirect credential isolation, seek/resume, subtitles, offline playback, interruptions and network loss. |
| Current stable iPad | Rotation, multitasking, RTL, largest Dynamic Type, VoiceOver, Reduce Motion, PiP, background audio and lock-screen controls. |
| Two devices, Bluetooth and AirPlay receiver | Route switching, party sync, disconnect/reconnect, leave/end, and cleanup of playback sessions. |

Use real supported servers including the oldest supported deployment and
current release. Simulator checks and unsigned archives do not prove device
behavior, production signing, export, Apple processing or review acceptance.
The release command tests mock distribution; hosted execution and physical
device results require separate evidence.

## Crash triage and rollback

Collect the redacted crash report from Organizer, TestFlight feedback or
device Analytics Data. Match build, OS and binary image UUID to
`xcrun dwarfdump --uuid "$ARCHIVE/dSYMs/Mariner.app.dSYM"` before symbolication
in Xcode. Group by crashing stack and affected build, assess frequency and
impact, reproduce on matching hardware, and track the fix with a regression
test. Keep tokens, personal media titles and server addresses out of reports.

For a bad beta, halt distribution, expire the affected build and direct testers
to a still-valid compatible previous build if safe. For production, pause a
phased release where possible. Installed copies are not remotely downgraded.
Revert the offending change on a fix branch or restore known-good code with
forward-compatible persistence. Issue a higher build number (and a new store
version after public release), repeat verification and upgrade checks from
the affected version, then monitor crash rates and restore behavior. Do not
ask users to delete the app or erase Keychain data as a rollback.
