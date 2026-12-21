#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_file project.yml
require_file Mariner.xcodeproj/project.pbxproj
require_file Mariner.xcodeproj/xcshareddata/xcschemes/Mariner.xcscheme
require_file Mariner.xcodeproj/xcshareddata/xcschemes/MarinerUITests.xcscheme
require_file Mariner.xcodeproj/xcshareddata/xcschemes/MarinerMac.xcscheme
require_file MarinerMac/Resources/Info.plist
require_file MarinerMac/Resources/MarinerMac.entitlements
require_file MarinerMac/Resources/PrivacyInfo.xcprivacy
require_file MarinerMacTests/MacResourceTests.swift

mac_target="$(awk '/^  MarinerMac:$/{flag=1; next} flag && /^  [A-Za-z]/{exit} flag' project.yml)"
[ -n "$mac_target" ] || fail "project.yml must declare the MarinerMac target"
grep -q 'platform: macOS' <<< "$mac_target" || fail "MarinerMac must be a macOS target"
grep -qE 'deploymentTarget: "15\.0"' <<< "$mac_target" || fail "MarinerMac must target macOS 15"
grep -q 'product: MarinerKit' <<< "$mac_target" || fail "MarinerMac must depend on MarinerKit"
grep -q 'PRODUCT_BUNDLE_IDENTIFIER: com.marinerhq.marinermac' <<< "$mac_target" \
  || fail "MarinerMac must use its own bundle identifier"
grep -q 'PRODUCT_NAME: MarinerMac' <<< "$mac_target" || fail "MarinerMac product/module name must be MarinerMac"
grep -q 'INFOPLIST_FILE: MarinerMac/Resources/Info.plist' <<< "$mac_target" \
  || fail "MarinerMac must use MarinerMac/Resources/Info.plist"
grep -q 'CODE_SIGN_ENTITLEMENTS: MarinerMac/Resources/MarinerMac.entitlements' <<< "$mac_target" \
  || fail "MarinerMac must use its sandbox entitlements"
grep -q 'CODE_SIGN_IDENTITY: "-"' <<< "$mac_target" || fail "MarinerMac must be ad hoc signed"
grep -q 'CODE_SIGN_STYLE: Manual' <<< "$mac_target" || fail "MarinerMac signing must be manual ad hoc"

grep -q '^  MarinerMacTests:' project.yml || fail "project.yml must declare MarinerMacTests"
grep -q 'MarinerMacTests' Mariner.xcodeproj/xcshareddata/xcschemes/MarinerMac.xcscheme \
  || fail "MarinerMac scheme must include hosted MarinerMacTests"

scheme_keys="$(awk '/^schemes:/{flag=1; next} flag && /^  [A-Za-z0-9_-]+:/{print $1}' project.yml)"
for scheme in Mariner MarinerUITests MarinerMac; do
  count="$(printf '%s\n' "$scheme_keys" | grep -c "^${scheme}:$" || true)"
  [ "$count" = "1" ] || fail "project.yml must declare the $scheme scheme exactly once (found $count)"
done

if grep -q 'DEVELOPMENT_TEAM' project.yml; then
  fail "project.yml must not declare a development team"
fi
if grep -Eq 'DEVELOPMENT_TEAM = [^;]+;' Mariner.xcodeproj/project.pbxproj; then
  fail "Mariner.xcodeproj must not declare a development team"
fi

for locale in en fr de ar es pt; do
  strings="MarinerMac/Resources/${locale}.lproj/InfoPlist.strings"
  require_file "$strings"
  plutil -lint "$strings" >/dev/null || fail "$strings must be a valid strings file"
done

python3 - <<'PY'
import json
import plistlib
import struct
from pathlib import Path

root = Path(".")

with open(root / "MarinerMac/Resources/Info.plist", "rb") as handle:
    info = plistlib.load(handle)
if info.get("CFBundleIdentifier") != "$(PRODUCT_BUNDLE_IDENTIFIER)":
    raise SystemExit("INFO: Info.plist must use the target bundle identifier")
if info.get("LSMinimumSystemVersion") != "$(MACOSX_DEPLOYMENT_TARGET)":
    raise SystemExit("INFO: Info.plist must derive LSMinimumSystemVersion from the deployment target")
if info.get("CFBundleDisplayName") != "Mariner":
    raise SystemExit("INFO: Info.plist display name must be Mariner")
if not str(info.get("NSLocalNetworkUsageDescription", "")).strip():
    raise SystemExit("INFO: Info.plist must explain local network use")
if info.get("NSAppTransportSecurity", {}).get("NSAllowsArbitraryLoads") is not True:
    raise SystemExit("INFO: Info.plist must allow self-hosted HTTP via ATS")

with open(root / "MarinerMac/Resources/MarinerMac.entitlements", "rb") as handle:
    entitlements = plistlib.load(handle)
for key in ("com.apple.security.app-sandbox", "com.apple.security.network.client"):
    if entitlements.get(key) is not True:
        raise SystemExit(f"ENTITLEMENTS: missing {key}")

with open(root / "MarinerMac/Resources/PrivacyInfo.xcprivacy", "rb") as handle:
    privacy = plistlib.load(handle)
if privacy.get("NSPrivacyTracking") is not False:
    raise SystemExit("PRIVACY: tracking must be false")
if privacy.get("NSPrivacyCollectedDataTypes") != []:
    raise SystemExit("PRIVACY: collected data types must be empty")

portlight = root / "MarinerMac/Resources/Assets.xcassets/PortLight.imageset"
portlight_json = json.loads((portlight / "Contents.json").read_text(encoding="utf-8"))
if portlight_json["images"][0].get("filename") != "port-light.svg":
    raise SystemExit("ASSETS: PortLight imageset must reference port-light.svg")
ios_svg = (root / "Mariner/Resources/Assets.xcassets/PortLight.imageset/port-light.svg").read_bytes()
if (portlight / "port-light.svg").read_bytes() != ios_svg:
    raise SystemExit("ASSETS: macOS Port Light must reuse the shipped iOS asset byte for byte")

icon_dir = root / "MarinerMac/Resources/Assets.xcassets/AppIcon.appiconset"
icon_json = json.loads((icon_dir / "Contents.json").read_text(encoding="utf-8"))
expected = {
    ("16x16", "1x"): 16,
    ("16x16", "2x"): 32,
    ("32x32", "1x"): 32,
    ("32x32", "2x"): 64,
    ("128x128", "1x"): 128,
    ("128x128", "2x"): 256,
    ("256x256", "1x"): 256,
    ("256x256", "2x"): 512,
    ("512x512", "1x"): 512,
    ("512x512", "2x"): 1024,
}
found = {}
for image in icon_json.get("images", []):
    if image.get("idiom") != "mac":
        raise SystemExit("ICON: app icon entries must use the mac idiom")
    key = (image.get("size"), image.get("scale"))
    if key not in expected:
        raise SystemExit(f"ICON: unexpected slot {key}")
    asset = icon_dir / image["filename"]
    if not asset.is_file():
        raise SystemExit(f"ICON: missing {asset}")
    data = asset.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise SystemExit(f"ICON: {asset} is not a PNG")
    width, height = struct.unpack(">II", data[16:24])
    pixels = expected[key]
    if (width, height) != (pixels, pixels):
        raise SystemExit(f"ICON: {asset} is {width}x{height}, expected {pixels}x{pixels}")
    found[key] = asset
if set(found) != set(expected):
    raise SystemExit(f"ICON: missing slots {sorted(set(expected) - set(found))}")
source_icon = root / "Mariner/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
if found[("512x512", "2x")].read_bytes() != source_icon.read_bytes():
    raise SystemExit("ICON: 1024px macOS icon must reuse the existing app icon asset")
PY

for gate in macos-build macos-test; do
  file="scripts/verify/${gate}.sh"
  require_file "$file"
  [ -x "$file" ] || fail "$file must be executable"
  grep -qE "^[[:space:]]+add_gate $gate$" scripts/verify.sh \
    || fail "scripts/verify.sh does not wire gate: $gate"
done
grep -q 'macos-build' scripts/verify/lib.sh || fail "scope detection must include macos-build"
grep -q 'macos-test' scripts/verify/lib.sh || fail "scope detection must include macos-test"
grep -q 'MarinerMac' docs/testing.md || fail "docs/testing.md must document the macOS target"
grep -q 'macos-build' docs/testing.md || fail "docs/testing.md must document macos-build"
grep -q 'macos-test' docs/testing.md || fail "docs/testing.md must document macos-test"
grep -q 'MarinerMac' docs/architecture.md || fail "docs/architecture.md must document MarinerMac"
grep -q 'MarinerMac' README.md || fail "README.md must document MarinerMac"
grep -q 'MarinerMac' AGENTS.md || fail "AGENTS.md must document MarinerMac"
grep -q 'macos-build' CONTRIBUTING.md || fail "CONTRIBUTING.md must document macos-build"
grep -q '@Test' MarinerMacTests/MacResourceTests.swift \
  || fail "MacResourceTests must contain Swift Testing tests"
grep -q '^import Testing' MarinerMacTests/MacResourceTests.swift \
  || fail "MacResourceTests must use Swift Testing"

ok "macOS target, ad hoc sandbox signing, resources and gates intact"
