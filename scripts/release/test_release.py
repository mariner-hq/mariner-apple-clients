"""Exercise command boundaries without using a signing identity or contacting Apple."""

import contextlib
import io
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import Mock, patch

import release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        for target, value in (("OUTPUT", self.root), ("subprocess", Mock())):
            override = patch.object(release, target, value)
            override.start()
            self.addCleanup(override.stop)
        self.run_tool = release.subprocess.run

    def test_unsigned_disables_signing_and_validates_result(self):
        with patch.object(release, "validate") as validate:
            release.main(["unsigned"])
        command = self.run_tool.call_args.args[0]
        self.assertIn("CODE_SIGNING_ALLOWED=NO", command)
        self.assertIn("CODE_SIGNING_REQUIRED=NO", command)
        validate.assert_called_once_with(command[command.index("-archivePath") + 1], None)

    def test_signed_build_stops_before_distribution(self):
        with patch.object(release, "validate") as validate:
            release.main(["signed", "--team", "0123456789"])
        self.run_tool.assert_called_once()
        command = self.run_tool.call_args.args[0]
        self.assertIn("DEVELOPMENT_TEAM=0123456789", command)
        self.assertIn("CODE_SIGNING_ALLOWED=YES", command)
        self.assertNotIn("-exportArchive", command)
        validate.assert_called_once_with(command[command.index("-archivePath") + 1], "0123456789")

    def test_rejects_missing_authorization(self):
        for args in ([], ["signed"], ["signed", "--team", ""],
                     ["testflight", "--team", "0123456789", "app.xcarchive"]):
            with self.subTest(args=args), self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                release.main(args)
        self.run_tool.assert_not_called()

    def test_export_never_uploads_and_upload_is_internal_only(self):
        for action in ("export", "testflight"):
            archive = self.root / "app.xcarchive"
            args = [action, "--team", "0123456789", str(archive)]
            upload = action == "testflight"
            if upload:
                args.append("--confirm-upload")
            with patch.object(release, "validate") as validate:
                release.main(args)
            validate.assert_called_once_with(archive.resolve(), "0123456789")
            command = self.run_tool.call_args.args[0]
            options = plistlib.loads(command[command.index("-exportOptionsPlist") + 1].read_bytes())
            self.assertEqual(options["destination"], "upload" if upload else "export")
            self.assertEqual(options["testFlightInternalTestingOnly"], upload)
            self.assertFalse(options["manageAppVersionAndBuildNumber"])

    def test_rejects_wrong_bundle_before_export(self):
        app = self.root / "Products/Applications/Mariner.app"
        app.mkdir(parents=True)
        (self.root / "Info.plist").write_bytes(plistlib.dumps({
            "ApplicationProperties": {"ApplicationPath": "Applications/Mariner.app"},
        }))
        (app / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleSupportedPlatforms": ["iPhoneOS"],
            "CFBundleExecutable": "Mariner",
            "CFBundleIdentifier": "example.other",
        }))
        with self.assertRaisesRegex(ValueError, "Wrong bundle ID"):
            release.main(["export", "--team", "0123456789", str(self.root)])
        self.run_tool.assert_not_called()


if __name__ == "__main__":
    unittest.main()
