"""Build and inspect Mariner archives. Distribution is always a separate command."""

import argparse
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
OUTPUT = ROOT / ".build/release"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def uuids(path):
    output = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", path], text=True)
    return set(re.findall(r"^UUID: (\S+) \((\w+)\)", output, re.MULTILINE))


def validate(archive, team=None):
    props = plistlib.loads((archive / "Info.plist").read_bytes())["ApplicationProperties"]
    require(props["ApplicationPath"] == "Applications/Mariner.app", "Unexpected app path")
    app = archive / "Products" / props["ApplicationPath"]
    info = plistlib.loads((app / "Info.plist").read_bytes())
    require(info["CFBundleSupportedPlatforms"] == ["iPhoneOS"], "Expected device build")
    require(info["CFBundleExecutable"] == "Mariner", "Unexpected executable")
    require(info["CFBundleIdentifier"] == "com.marinerhq.mariner", "Wrong bundle ID")
    for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion"):
        require(info[key] and info[key] == props[key], f"Missing or inconsistent {key}")

    privacy = plistlib.loads((app / "PrivacyInfo.xcprivacy").read_bytes())
    require(privacy["NSPrivacyTracking"] is False and not privacy["NSPrivacyCollectedDataTypes"],
            "Review changed privacy declarations")
    require(any(entry["NSPrivacyAccessedAPIType"] == "NSPrivacyAccessedAPICategoryUserDefaults"
                and "CA92.1" in entry["NSPrivacyAccessedAPITypeReasons"]
                for entry in privacy["NSPrivacyAccessedAPITypes"]), "Missing UserDefaults reason")
    for locale in ("en", "fr", "de", "ar", "es", "pt"):
        strings = plistlib.loads((app / f"{locale}.lproj/InfoPlist.strings").read_bytes())
        require(strings["NSLocalNetworkUsageDescription"].strip(), f"Empty {locale} LAN prompt")

    binary = uuids(app / "Mariner")
    require(any(arch == "arm64" for _, arch in binary), "Missing arm64 executable")
    symbols = archive / "dSYMs/Mariner.app.dSYM/Contents/Resources/DWARF/Mariner"
    require(symbols.is_file() and binary == uuids(symbols), "Missing or mismatched dSYM")
    if team:
        require(props["Team"] == team and props["SigningIdentity"], "Wrong team or unsigned app")
        subprocess.run(["codesign", "--verify", "--strict", app], check=True)
    else:
        require(not props["SigningIdentity"] and not (app / "_CodeSignature").exists(),
                "Unexpected signature in unsigned archive")
    print(f"Validated {info['CFBundleShortVersionString']} ({info['CFBundleVersion']}): {archive}")


def build(directory, team):
    archive = directory / "Mariner.xcarchive"
    signing = ([f"DEVELOPMENT_TEAM={team}", "CODE_SIGNING_ALLOWED=YES"] if team else
               ["CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO"])
    subprocess.run([
        "xcodebuild", "-quiet", "-project", "Mariner.xcodeproj", "-scheme", "Mariner",
        "-configuration", "Release", "-destination", "generic/platform=iOS",
        "-derivedDataPath", directory / "DerivedData", "-archivePath", archive,
        "-resultBundlePath", directory / "archive.xcresult", *signing, "archive",
    ], cwd=ROOT, check=True)
    validate(archive, team)


def distribute(directory, archive, team, upload):
    validate(archive, team)
    options = directory / "ExportOptions.plist"
    options.write_bytes(plistlib.dumps({
        "method": "app-store-connect",
        "destination": "upload" if upload else "export",
        "teamID": team,
        "signingStyle": "automatic",
        "manageAppVersionAndBuildNumber": False,
        "uploadSymbols": True,
        "testFlightInternalTestingOnly": upload,
    }))
    subprocess.run([
        "xcodebuild", "-exportArchive", "-archivePath", archive,
        "-exportOptionsPlist", options, "-exportPath", directory / "export",
    ], check=True)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("unsigned")
    for action in ("signed", "export", "testflight"):
        command = commands.add_parser(action, allow_abbrev=False)
        command.add_argument("--team", required=True)
        if action != "signed":
            command.add_argument("archive", type=Path)
        if action == "testflight":
            command.add_argument("--confirm-upload", action="store_true", required=True)
    args = parser.parse_args(argv)
    team = getattr(args, "team", None)
    if team is not None and not re.fullmatch("[A-Z0-9]{10}", team):
        parser.error("Expected a 10-character Apple team ID")
    OUTPUT.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix=args.action + "-", dir=OUTPUT))
    print(f"Release output: {directory}", flush=True)
    if args.action in ("unsigned", "signed"):
        build(directory, team)
    else:
        distribute(directory, args.archive.resolve(), team, args.action == "testflight")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        raise SystemExit(f"Release failed: {error}")
