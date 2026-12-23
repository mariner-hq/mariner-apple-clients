# Mariner release runbook

This runbook covers the iOS `Mariner` app distribution path. The macOS 15
`MarinerMac` v1-RC candidate is a locally ad hoc signed development build for
Nour's testing (ADR-017), not an iOS distribution artifact and not
distribution signed or notarized; its validation boundary is below.

## macOS v1-RC development candidate

The MarinerMac v1-RC candidate is the native macOS 15
development build in the same Xcode project. It implements the full native
scope in ADR-017 and is signed ad hoc with no Apple Developer team, runs in App
Sandbox with outbound network access, and ships the packaged privacy manifest,
six localized local network usage prompts, shared Port Light asset and complete
macOS AppIcon. It is prepared for Nour's local testing only and must not be
presented as a distribution release.

From a clean checkout, run the guards and macOS gates:

```sh
bash scripts/verify.sh --only=guards
bash scripts/verify.sh --only=macos-build,macos-test
```

`macos-build` checks the Debug build, absent compiler warnings, ad hoc
signature with no team identifier and sandbox/network client entitlements.
Run `macos-test` in an unlocked GUI session with the hosted accessibility
tree available. A rendering snapshot does not prove interaction coverage.

`macos-test` runs the hosted `MarinerMacTests` Swift Testing suite covering
packaged resources, models and stores, rendering and hosted journeys. These
gates use stub transport and generated local media; they do not exercise a real
server, real media streaming or system hardware.

Before treating a later Mac build as distribution ready, record pass/fail and
redacted evidence for each manual and hardware row:

| Area | Required checks |
|---|---|
| Real server and media | Sign in over HTTP and HTTPS, load Home/artwork, browse/search/filter/sort, open details/favorites/collections/smart playlists, play direct and HLS fallback with resume, subtitles, chapters, trickplay, Next Up, download/save/offline play/delete/recovery and watch parties. |
| Native full screen | Enter and exit a real macOS full-screen Space during playback; verify playback continues, window chrome restores and focus returns on close. |
| Picture in Picture and AirPlay | Start/stop a real Picture in Picture window, route audio/video to a real AirPlay receiver, verify Now Playing metadata and remote play/pause/seek. |
| Accessibility and visual review | VoiceOver traversal, labels, contrast, six locales and Arabic RTL, themes, Easy Reading and accessibility text sizes, minimum window size, menus, keyboard focus and pointer behavior. |
| Offline isolation and recovery | Confirm local copies and progress stay account-scoped across sign-out, account switch and relaunch; test legacy pending removal recovery and missing-copy error handling without online fallback. |
| Distribution | Developer ID and distribution signing, notarization, packaging and update path remain separate future work; ad hoc signing does not cover notarization or App Store/TestFlight distribution. |

Simulator, hosted test and ad hoc build results do not prove these items. See
[testing.md](testing.md#macos-v1-rc-development-candidate) for the automated
coverage summary and local server steps.

## Reproduce verification

Use a clean checkout of the candidate SHA, full Xcode 27.3 (27C47), an
available iPhone simulator, Python 3.9+ and XcodeGen 2.49.1. Select the
intended Xcode explicitly with `DEVELOPER_DIR`; the verify scripts only fall
back to `/Applications/Xcode.app` when `xcode-select` points at Command Line
Tools, so set it explicitly when Xcode is installed elsewhere or more than one
Xcode is present. Run from the repo root:

```sh
export DEVELOPER_DIR=/Applications/Xcode_27.3.app/Contents/Developer
test "$(xcodebuild -version)" = $'Xcode 27.3\nBuild version 27C47'
test "$(xcodegen --version)" = 'Version: 2.49.1'
bash scripts/verify.sh --all
python3 -B scripts/release/test_release.py
python3 scripts/release/release.py unsigned
```

If XcodeGen 2.49.1 is not already on `PATH`, unpack the pinned release and
verify its digest before use:

```sh
tmp="$(mktemp -d)"
curl --fail --location --retry 3 -o "$tmp/xcodegen.zip" \
  https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip
(cd "$tmp" && echo '85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b  xcodegen.zip' | shasum -a 256 -c - && unzip -q xcodegen.zip)
export PATH="$tmp/xcodegen/bin:$PATH"
```

The probes fail early on a different Xcode build or XcodeGen version.
`scripts/verify.sh --all` runs guards, kit tests, coverage, iOS build and
simulator tests, UI tests, the Release device build, macOS build and hosted
tests, and project drift. `kit-test` streams the full Swift Testing output to
its outer log and checks the captured output for a nonzero passing
`Test run with ...` summary. `ios-test` and `macos-test` keep their own
xcodebuild logs, require `** TEST SUCCEEDED **`, and reject zero-test or
failed Swift Testing summaries. `python3 -B
scripts/release/test_release.py` checks the release command boundaries,
workflow safety invariants and Swift Testing summary behavior without building
an app or contacting Apple. Logs land in `.build/verify-logs/`.

### CI toolchain and runner notes

The [verification workflow](../.github/workflows/verify.yml) uses the
GitHub-hosted `xcode-27` label and pins Xcode 27.3 (27C47) at
`/Applications/Xcode_27.3.app/Contents/Developer`. The
[xcode-27 arm64 image readme](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)
documents the installed Xcode build, iOS 27.3 device and simulator SDKs, and
the preinstalled simulator devices for that image version. The workflow pins
the Xcode build (27.3, build 27C47), which supplies the iOS 27.3 SDKs on that
image, rather than a specific simulator OS: `ios-test` selects an available
iPhone simulator and `ui-test` creates a disposable simulator on the newest
installed runtime. Check `xcrun simctl list runtimes` and available devices on
the runner before claiming a specific simulator OS.

The workflow installs XcodeGen 2.49.1 and verifies the release zip against
SHA-256 `85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b`
and `Version: 2.49.1`, matching the
[XcodeGen 2.49.1 release](https://api.github.com/repos/yonaskolb/XcodeGen/releases/tags/2.49.1).
It pins `actions/checkout` and `actions/upload-artifact` to full commit SHAs,
requests `contents: read` only, and does not use `pull_request_target` or
self-hosted runners. The 120-minute job timeout keeps the full gate sequence
reachable on the standard hosted runner. The runner image can roll; a changed
Xcode build, missing alias, changed digest or changed tool version fails the
preflight checks. When refreshing pins, verify the image inventory, download
digest, extracted tool version, simulator runtime, project drift, full gates
and unsigned archive before merging.

A job can also end before any step runs, with zero steps, an empty runner name
and the annotation "The job was not acquired by Runner of type hosted even
after multiple attempts". That means no workflow step executed; confirm GitHub
status and repository or organization runner settings, and keep the failure
distinct from gate failures. Do not change the hosted label, lower the Xcode
version, move public pull requests to self-hosted runners or reduce gates until
a workflow problem is established. The release owner can re-run only the
unacquired job from the Actions UI or with
`gh run rerun <run-id> --job <job-id>`, avoiding repeated loops. Success
evidence is a job assigned to a named hosted runner with every step green:
"Check Xcode 27.3 (27C47)", "Install XcodeGen 2.49.1", "Run all verification
gates" printing `Gates: guards kit-test coverage ios-build ios-test ui-test
release-build macos-build macos-test project-drift` and `PASS` for every gate,
`OK -- all selected gates passed.`, the release tooling tests passing, and
"Check release tooling and unsigned archive" printing
`Validated <version> (<build>): ...` matching `project.yml`.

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
   and `CURRENT_PROJECT_VERSION` to a new increasing integer. `project.yml` is
   the source of truth for the current values; confirm them there. Check App
   Store Connect for already used builds, including internal tests. Regenerate
   with `xcodegen generate`, review and commit both project representations,
   and run the commands above. Keep `com.marinerhq.mariner`, the device-only
   Keychain service and the signing team used for existing installs for
   update continuity. Record the SHA, version, build and tool versions.
2. Verify the app record, authorized Xcode account, team, signing
   identities/private keys in Keychain and matching local provisioning profiles.
   Confirm which App Store Connect agreements, tax, banking and role
   requirements apply to the release owner's account. The project uses
   automatic signing. The commands do not request provisioning updates. Resolve
   missing profiles with the team before retrying. Keep credentials, profiles,
   team IDs, signing settings and export products out of git.
3. Review the privacy report, App Store disclosures, encryption declaration,
   LAN prompt, HTTP/ATS justification, background audio and review access.
   App Review needs a live server and account: run a demo server reachable for
   the review window (HTTPS preferred with a stable certificate), create a
   demo viewer account and a second account if party chat needs review, put
   the server address and credentials in Notes for Review, and use licensed or
   public-domain demo media with metadata, artwork and optional subtitles. Do
   not use personal or copyrighted media, and keep the demo server reachable
   until review completes. Complete App Store Connect metadata including the
   public privacy policy URL, support URL, App Privacy answers, age rating
   (party chat and profiles are user content), export compliance and iPad
   screenshots. Confirm the intended internal tester groups and automatic
   distribution settings before upload. Internal TestFlight builds cannot be
   promoted externally; external TestFlight or App Store review is a separate
   submission with its own review access.

## Distribution review checklist

Complete these items with the release owner before external TestFlight or App
Store submission, and verify current requirements in the App Store Review
Guidelines and App Store Connect at submission time. This checklist is not
legal advice.

- Privacy policy and support: publish an authoritative privacy policy and
  support contact. Enter the privacy policy URL in App Store Connect and make
  it reachable inside the app before sign-in and after sign-in in every layout,
  including simple and kid navigation and macOS. Confirm the policy explains
  local app data (Keychain session and device tokens, UserDefaults server
  address and UI preferences, app-container offline copies), server-side data
  controlled by the self-hosted server, retention and deletion, and how to ask
  questions. Never ship a placeholder link.
- App privacy, manifests and purpose strings: keep both `PrivacyInfo.xcprivacy`
  files and App Store Connect privacy answers aligned with actual code. They
  currently declare no tracking, no collected data and UserDefaults reason
  `CA92.1`; reconcile any changes with the privacy report generated after
  uploading the archive. Apple defines required-reason API categories in the
  [NSPrivacyAccessedAPIType documentation](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype);
  verify actual API use against that official list and do not add declarations
  speculatively. Confirm Info.plist values (ATS arbitrary loads for self-hosted
  HTTP with a cleartext login warning, background audio, six localized local
  network prompts, encryption declaration). Confirm the account model in review
  notes: the app signs in to a self-hosted server and server admins manage
  accounts; verify whether a supported in-app account deletion path is needed.
- Watch parties and user content: party chat, reactions, display names and
  avatars are user content. Confirm filtering, reporting, blocking and
  published support contact expectations for the review scope against the
  current server contract (do not invent endpoints). Parties are self-hosted
  and limited to accounts on that server; document that scope in Notes for
  Review.
- Player and public APIs: the player uses public AVFoundation, AVKit and
  MediaPlayer APIs. Inspect the signed archive and re-audit after player
  changes; do not add private APIs, dynamic code loading, hidden features or
  undocumented hooks.
- Donations: Donate links to GitHub Sponsors in the system browser, with no
  in-app payment UI, paywall or feature unlock. Confirm external donation link
  expectations and Sponsors eligibility for the target storefronts before
  submission; keep donations separate from feature access.
- TestFlight and review access: internal TestFlight needs a processed build
  with current metadata and compliance. External TestFlight or App Store
  review additionally needs the live demo server, demo credentials, licensed
  or public-domain demo media, privacy policy and support URLs, age rating
  answers and detailed Notes for Review. A signed IPA or unsigned archive is
  not review approval.

### Platform and continuity notes

- iOS identity: bundle ID `com.marinerhq.mariner`; session and device tokens
  use the device-only Keychain generic-password service `com.marinerhq.mariner`,
  account `session`. Saved server address uses UserDefaults key
  `mariner.lastServerAddress`; offline copies live under Application Support
  `Mariner/Downloads`, partitioned by server and user. Use the same bundle ID,
  Keychain service and signing team for updates so existing installs keep
  sessions, saved servers, preferences and offline copies. Do not ask users to
  delete the app or erase Keychain data as a rollback.
- Version and build: every upload needs a new unique increasing build integer;
  never reuse an accepted build. The candidate preparation step owns the bump,
  project generation, review and commit. `release.py testflight` disables
  Xcode build renumbering and uploads internal TestFlight only; no workflow
  submits for App Review.
- Signing and App Store Connect: the release owner verifies team access, an
  authorized Xcode account, the app record for `com.marinerhq.mariner`, signing
  certificates and provisioning profiles. The project uses automatic signing;
  the team is supplied locally through `--team` and the ignored
  `Local.xcconfig`. No team ID, credentials, profiles or export products
  belong in git.
- iPad: the iOS target supports device family 1 and 2 with iPadOS 18 floor
  and all orientations. Real iPad hardware sign-off (rotation, multitasking,
  layout, RTL, Dynamic Type, VoiceOver, PiP, background audio, lock-screen
  controls) and iPad screenshots are required; simulator results do not
  replace them.
- macOS boundary: `MarinerMac` is a separate macOS 15 target with bundle ID
  `com.marinerhq.marinermac`, ad hoc manual signing without a team identifier,
  App Sandbox and network client entitlement. It is a local development
  candidate only: not distribution signed, not notarized, not part of the iOS
  archive, TestFlight or App Store record, and not a distribution artifact.
  Developer ID, notarization or Mac App Store distribution is separate future
  work. Offering the iOS app on Apple silicon Macs through App Store Connect
  is a separate choice and does not validate `MarinerMac`.

## Explicit local commands

Set `TEAM_ID` locally to the ten-character Apple team ID used for signing.
Execute each step deliberately. Stop on any failure.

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
| iPhone on iOS 18 and iPad on iPadOS 18 | Upgrade from previous signed build without deleting it. Verify saved server, Keychain restore, preferences, downloads, relaunch, session expiry, account switch and same-account download retention after sign-out. |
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
