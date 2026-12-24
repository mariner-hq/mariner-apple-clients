"""Focused differential and adversarial tests for the batched ADR guard scans."""

import os
import shlex
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
GUARDS = ROOT / "scripts/adr/guards"
LIB = GUARDS / "lib.sh"

EM_DASH = chr(0x2014)
MDASH_ENTITY = "&md" + "ash;"
MDASH_NUMERIC = "&#82" + "12;"

LEGACY_SWIFT_GREP = r'''
legacy_swift_grep() {
  local pattern="$1"
  shift
  find "$@" -name '*.swift' \
    -not -path '*/Tests/*' \
    -not -path '*/.build/*' \
    -not -path '*/DerivedData/*' 2>/dev/null \
    | sort \
    | while IFS= read -r file; do
        [ -n "$file" ] || continue
        sed -E '/^[[:space:]]*\/\//d' "$file" \
          | grep -nE "$pattern" \
          | awk -v f="$file" '{print f ":" $0}' || true
      done
}
'''

BANNED = r'(\btry!|\bas!|fatalError\(|unsafeBitCast\(|\bunsafeFlags\b|(^|[^[:alnum:]_])print\()'


def clean_env(overrides=None):
    env = dict(os.environ)
    env.pop("MARINER_GUARD_BATCH_FILES", None)
    env.pop("MARINER_GUARD_BATCH_BYTES", None)
    if overrides:
        for key, value in overrides.items():
            env[key] = str(value)
    return env


def write_file(path, content, mode="w"):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open(mode, encoding=None if "b" in mode else "utf-8") as handle:
        handle.write(content)


def install_guards(repo):
    dest = repo / "scripts/adr/guards"
    dest.mkdir(parents=True, exist_ok=True)
    for name in ("lib.sh", "adr-004.sh", "adr-006.sh", "adr-009.sh"):
        shutil.copy2(GUARDS / name, dest / name)


class SwiftGrepDifferentialTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)

    def run_swift_grep(self, pattern, paths, legacy=False, overrides=None):
        fn = "legacy_swift_grep" if legacy else "swift_grep"
        code = (
            f'. "{LIB}"\n'
            + (LEGACY_SWIFT_GREP if legacy else "")
            + f'\n{fn} "$1" "${{@:2}}"\n'
        )
        return subprocess.run(
            ["/bin/bash", "-c", code, "bash", pattern, *[str(path) for path in paths]],
            cwd=ROOT,
            env=clean_env(overrides),
            text=True,
            capture_output=True,
            timeout=30,
        )

    def make_fixture(self):
        root = self.base / "swift fixture with space"
        sources = root / "Sources With Space"
        write_file(
            sources / "Alpha.swift",
            "\n".join(
                [
                    "let ok = 1",
                    "// try! print( fatalError(",
                    "   // as! unsafeBitCast(",
                    "let bad = try! go()",
                    "let inline = 1 // try!",
                    "retry! x",
                    "_try! y",
                    "sprint(1)",
                    "print(2)",
                    "let cell = Color.white",
                    "let notWhite = Color.whiteSmoke",
                    "let flags = unsafeFlags",
                    "let notFlags = unsafeFlagsExtra",
                    "",
                ]
            ),
        )
        write_file(
            sources / "Z Last File.swift",
            'let x = 1\nfatalError("last")\nlet y = items.first!\n',
        )
        write_file(sources / "Only Comments.swift", "// try!\n   // print(2)\n")
        write_file(sources / "Tests" / "Excluded.swift", "try!\n")
        write_file(sources / ".build" / "Excluded.swift", "try!\n")
        write_file(sources / "DerivedData" / "Excluded.swift", "try!\n")
        write_file(
            sources / "bin.swift",
            b"hello\x00world\ntry! x\n",
            mode="wb",
        )
        return root, sources

    def assert_same(self, pattern, paths, overrides=None):
        legacy = self.run_swift_grep(pattern, paths, legacy=True)
        new = self.run_swift_grep(pattern, paths, overrides=overrides)
        self.assertEqual(new.returncode, legacy.returncode)
        self.assertEqual(new.stdout, legacy.stdout)
        self.assertEqual(new.stderr, legacy.stderr)
        return new

    def test_differential_word_boundaries_comments_spaces_and_exclusions(self):
        _root, sources = self.make_fixture()
        for overrides in (
            {"MARINER_GUARD_BATCH_FILES": 1},
            {"MARINER_GUARD_BATCH_BYTES": 40},
            {"MARINER_GUARD_BATCH_FILES": 2, "MARINER_GUARD_BATCH_BYTES": 120},
        ):
            with self.subTest(overrides=overrides):
                result = self.assert_same(BANNED, [sources], overrides=overrides)
                self.assertIn(str(sources / "Z Last File.swift"), result.stdout)
                self.assertIn(str(sources / "Alpha.swift"), result.stdout)
                self.assertIn("bin.swift:Binary file (standard input) matches", result.stdout)
                self.assertNotIn("Excluded.swift", result.stdout)

    def test_differential_word_boundary_pattern(self):
        _root, sources = self.make_fixture()
        result = self.assert_same(
            r"\.white\b", [sources], overrides={"MARINER_GUARD_BATCH_FILES": 1}
        )
        self.assertIn("Color.white\n", result.stdout)
        self.assertNotIn("Color.whiteSmoke", result.stdout)

    def test_differential_single_file_path_with_spaces(self):
        _root, sources = self.make_fixture()
        alpha = sources / "Alpha.swift"
        self.assert_same(BANNED, [alpha], overrides={"MARINER_GUARD_BATCH_FILES": 1})

    def test_differential_missing_path_keeps_output_and_status(self):
        _root, sources = self.make_fixture()
        missing = self.base / "missing path"
        result = self.assert_same(
            BANNED, [sources, missing], overrides={"MARINER_GUARD_BATCH_FILES": 1}
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn(str(sources / "Alpha.swift"), result.stdout)

    def test_default_batch_reaches_last_spaced_file(self):
        sources = self.base / "default batch fixture" / "Sources"
        sources.mkdir(parents=True)
        for index in range(300):
            write_file(sources / f"File{index:03d}.swift", "// harmless\n")
        last = sources / "Z Last With Space.swift"
        write_file(last, "let value = 1\ntry! fail()\n")
        result = self.run_swift_grep(BANNED, [sources])
        self.assertEqual(result.returncode, 0)
        self.assertIn(f"{last}:2:try! fail()", result.stdout)

    def test_grep_error_is_propagated(self):
        _root, sources = self.make_fixture()
        result = self.run_swift_grep("[", [sources])
        self.assertNotEqual(result.returncode, 0)


class GuardFixtureSupport(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)

    def run_guard(self, repo, name, overrides=None):
        return subprocess.run(
            ["/bin/bash", str(repo / "scripts/adr/guards" / name)],
            cwd=repo,
            env=clean_env(overrides),
            text=True,
            capture_output=True,
            timeout=30,
        )

    def make_adr004_fixture(self):
        repo = Path(tempfile.mkdtemp(dir=self.base, prefix="adr004 fixture with space "))
        install_guards(repo)
        write_file(
            repo / "Packages/MarinerKit/Package.swift",
            'let package = Package(\n'
            '  name: "MarinerKit",\n'
            '  targets: [.testTarget(name: "MarinerKitTests", dependencies: ["MarinerKit"])]\n'
            ')\n',
        )
        write_file(
            repo / "Packages/MarinerKit/Tests/MarinerKitTests/Baseline.swift",
            "import Testing\n"
            "@Suite(\"baseline\") struct Baseline {\n"
            "  @Test func covers() {\n"
            "    _ = MarinerClient.self\n"
            "    _ = HomeResponse.self\n"
            "    _ = MediaItem.self\n"
            "    _ = SessionStore.self\n"
            "    _ = MarinerPalette.self\n"
            "    // .skip(by: \"reason\")\n"
            "  }\n"
            "}\n",
        )
        write_file(
            repo / "MarinerTests/BaselineTests.swift",
            "import Testing\n@Suite struct BaselineTests { @Test func baseline() {} }\n",
        )
        write_file(
            repo / "MarinerMacTests/BaselineTests.swift",
            "import Testing\n@Suite struct BaselineTests { @Test func baseline() {} }\n",
        )
        write_file(
            repo / "MarinerUITests/BaselineUITests.swift",
            "import XCTest\n"
            "final class BaselineUITests: XCTestCase {\n"
            "  func testAudit() {\n"
            "    let app = XCUIApplication()\n"
            "    try app.performAccessibilityAudit()\n"
            "  }\n"
            "}\n",
        )
        write_file(
            repo / "project.yml",
            "targets:\n"
            "  MarinerMacTests:\n"
            '    TEST_HOST: "$(BUILT_PRODUCTS_DIR)/MarinerMac.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/MarinerMac"\n'
            "  MarinerUITests:\n"
            "    type: bundle.ui-testing\n"
            "  MarinerTests:\n"
            "    type: bundle.unit-test\n",
        )
        write_file(repo / "scripts/verify/ui_fixture.py", "")
        write_file(repo / "scripts/verify/test_coverage_harness.py", "")
        write_file(
            repo / "scripts/verify/guards.sh",
            "#!/usr/bin/env bash\npython3 -B scripts/verify/test_coverage_harness.py\n",
        )
        write_file(
            repo / "scripts/verify/coverage.sh",
            "#!/usr/bin/env bash\n"
            ': "${MARINER_MIN_LINE_COVERAGE:-90}"\n'
            "# 90 <= Decimal(sys.argv[1]) <= 100\n"
            "# covered_lines * Decimal(100) < minimum * total_lines\n"
            "# -ignore-filename-regex='Tests/|\\.build/'\n",
        )
        write_file(repo / "scripts/verify/macos-build.sh", "#!/usr/bin/env bash\n:\n")
        write_file(repo / "scripts/verify/macos-test.sh", "#!/usr/bin/env bash\n:\n")
        write_file(repo / "scripts/verify.sh", "# coverage macos-build macos-test\n")
        for script in (
            repo / "scripts/verify/guards.sh",
            repo / "scripts/verify/coverage.sh",
            repo / "scripts/verify/macos-build.sh",
            repo / "scripts/verify/macos-test.sh",
        ):
            script.chmod(0o755)
        return repo

    def make_adr006_fixture(self):
        repo = Path(tempfile.mkdtemp(dir=self.base, prefix="adr006 fixture with space "))
        install_guards(repo)
        allowlist_dir = repo / "scripts/adr"
        allowlist_dir.mkdir(parents=True, exist_ok=True)
        shutil.copy2(
            ROOT / "scripts/adr/module-size-allowlist.txt",
            allowlist_dir / "module-size-allowlist.txt",
        )
        write_file(repo / "Mariner/Good.swift", "// try! comment is ignored\nstruct Good {}\n")
        write_file(repo / "MarinerMac/MacGood.swift", "struct MacGood {}\n")
        write_file(repo / "Packages/MarinerKit/Sources/KitGood.swift", "struct KitGood {}\n")
        return repo

    def make_adr009_fixture(self):
        repo = Path(tempfile.mkdtemp(dir=self.base, prefix="adr009 fixture with space "))
        install_guards(repo)
        write_file(repo / "README.md", "index: .agents/decisions/README.md\n")
        write_file(
            repo / "AGENTS.md",
            "index: .agents/decisions/README.md\ntooling: scripts/adr/adr.py\n",
        )
        write_file(repo / ".agents/decisions/README.md", "decisions\n")
        write_file(repo / "docs/architecture.md", "architecture\n")
        write_file(repo / "docs/testing.md", "testing\n")
        write_file(
            repo / "scripts/adr/adr.py",
            "#!/usr/bin/env python3\nimport sys\nsys.exit(0)\n",
        )
        write_file(repo / "notes/baseline.txt", "plain text\n")
        return repo


class Adr004ScanTests(GuardFixtureSupport):
    def test_baseline_passes_and_allows_skip_by(self):
        repo = self.make_adr004_fixture()
        result = self.run_guard(repo, "adr-004.sh", {"MARINER_GUARD_BATCH_FILES": 1})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("OK - test suite structure", result.stdout)

    def test_default_batch_catches_last_spaced_kit_file(self):
        repo = self.make_adr004_fixture()
        spaced = repo / "Packages/MarinerKit/Tests/MarinerKitTests/Dir With Space"
        for index in range(300):
            write_file(
                spaced / f"File{index:03d}.swift",
                "import Testing\n@Suite struct S { @Test func f() {} }\n",
            )
        last = spaced / "Z Last.swift"
        write_file(last, "@Test func missingImport() {}\n")
        result = self.run_guard(repo, "adr-004.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(
            f"{last.relative_to(repo)} must use Swift Testing (import Testing)",
            result.stderr,
        )

    def test_catches_app_mac_ui_and_skip_markers_in_last_spaced_files(self):
        cases = [
            (
                "MarinerTests/Dir With Space/Z Last.swift",
                "import Testing\n@Suite struct MissingTest {}\n",
                "must contain Swift Testing @Test",
            ),
            (
                "MarinerMacTests/Dir With Space/Z Last.swift",
                "import Testing\nimport XCTest\n@Suite struct Bad { @Test func f() {} }\n",
                "must not use XCTest unless an ADR allows it",
            ),
            (
                "MarinerUITests/Dir With Space/Bad UI.swift",
                "import XCTest\nfinal class BadUITests {}\n",
                "XCTest is only for application UI automation",
            ),
            (
                "Packages/MarinerKit/Tests/MarinerKitTests/Dir With Space/Z Skip.swift",
                "import Testing\n@Suite struct Skip { @Test func f() {} }\n"
                "// .disabled(\"blocked\")\n",
                "disabled/skipped/focused tests are not allowed",
            ),
        ]
        for relative, content, message in cases:
            with self.subTest(file=relative):
                repo = self.make_adr004_fixture()
                write_file(repo / relative, content)
                result = self.run_guard(
                    repo, "adr-004.sh", {"MARINER_GUARD_BATCH_FILES": 2}
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertIn(relative, result.stderr)

    def test_unreadable_test_file_propagates_error(self):
        if hasattr(os, "geteuid") and os.geteuid() == 0:
            self.skipTest("root can read mode 000 files")
        repo = self.make_adr004_fixture()
        blocked = repo / "Packages/MarinerKit/Tests/MarinerKitTests/Dir With Space/Blocked.swift"
        write_file(blocked, "import Testing\n@Suite struct B { @Test func f() {} }\n")
        blocked.chmod(0o000)
        self.addCleanup(lambda: blocked.chmod(0o644))
        result = self.run_guard(repo, "adr-004.sh", {"MARINER_GUARD_BATCH_FILES": 2})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("could not read test file", result.stderr)


class Adr006ScanTests(GuardFixtureSupport):
    def test_baseline_passes_and_ignores_full_line_comments(self):
        repo = self.make_adr006_fixture()
        result = self.run_guard(repo, "adr-006.sh", {"MARINER_GUARD_BATCH_FILES": 1})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("OK - code organisation and Swift safety guard intact", result.stdout)

    def test_default_batch_catches_banned_symbol_in_last_spaced_path(self):
        repo = self.make_adr006_fixture()
        spaced = repo / "MarinerMac/Dir With Space"
        for index in range(300):
            write_file(spaced / f"File{index:03d}.swift", "struct StillGood {}\n")
        last = spaced / "ZLast.swift"
        write_file(last, "let value = try! make()\n")
        result = self.run_guard(repo, "adr-006.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(
            "banned unsafe/debug call in production code: "
            f"{last.relative_to(repo)}:1:let value = try! make()",
            result.stderr,
        )

    def test_catches_force_unwrap_in_last_spaced_path(self):
        repo = self.make_adr006_fixture()
        relative = "MarinerMac/Dir With Space/ZLast.swift"
        write_file(repo / relative, "let value = items.first! + 1\n")
        result = self.run_guard(repo, "adr-006.sh", {"MARINER_GUARD_BATCH_FILES": 2})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("force unwrap in production code", result.stderr)
        self.assertIn(relative, result.stderr)

    def test_line_budget_counts_newlines_and_honors_allowlist_with_spaces(self):
        repo = self.make_adr006_fixture()
        relative = "Mariner/Dir With Space/Big.swift"
        path = repo / relative
        write_file(path, "let value = 1\n" * 801)
        result = self.run_guard(repo, "adr-006.sh", {"MARINER_GUARD_BATCH_FILES": 2})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(
            f"{relative} has 801 lines (> 800); split it or add to "
            "scripts/adr/module-size-allowlist.txt",
            result.stderr,
        )

        write_file(path, "let value = 1\n" * 800 + "let tail = 2")
        result = self.run_guard(repo, "adr-006.sh", {"MARINER_GUARD_BATCH_FILES": 2})
        self.assertEqual(result.returncode, 0, result.stderr)

        write_file(path, "let value = 1\n" * 801)
        allowlist = repo / "scripts/adr/module-size-allowlist.txt"
        allowlist.write_text(allowlist.read_text(encoding="utf-8") + relative + "\n", encoding="utf-8")
        result = self.run_guard(repo, "adr-006.sh", {"MARINER_GUARD_BATCH_FILES": 2})
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_filename_conventions_catch_last_spaced_path(self):
        repo = self.make_adr006_fixture()
        bad = "MarinerMac/Dir With Space/1Bad.swift"
        write_file(repo / bad, "struct Bad {}\n")
        result = self.run_guard(repo, "adr-006.sh", {"MARINER_GUARD_BATCH_FILES": 1})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(
            f"Swift source filenames must be PascalCase: {bad}", result.stderr
        )

        (repo / bad).unlink()
        helper = "MarinerMac/Dir With Space/Utils.swift"
        write_file(repo / helper, "struct Utils {}\n")
        result = self.run_guard(repo, "adr-006.sh", {"MARINER_GUARD_BATCH_FILES": 1})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(
            f"forbidden helper filename (name it for its responsibility): {helper}",
            result.stderr,
        )

    def test_unreadable_source_propagates_error(self):
        if hasattr(os, "geteuid") and os.geteuid() == 0:
            self.skipTest("root can read mode 000 files")
        repo = self.make_adr006_fixture()
        blocked = repo / "Mariner/Dir With Space/Blocked.swift"
        write_file(blocked, "struct Blocked {}\n")
        blocked.chmod(0o000)
        self.addCleanup(lambda: blocked.chmod(0o644))
        result = self.run_guard(repo, "adr-006.sh", {"MARINER_GUARD_BATCH_FILES": 2})
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("OK - code organisation", result.stdout)


class InjectedGrepFailureTests(GuardFixtureSupport):
    def write_fake_grep(self, script):
        bin_dir = Path(tempfile.mkdtemp(dir=self.base, prefix="fake-grep-bin-"))
        fake = bin_dir / "grep"
        fake.write_text(script, encoding="utf-8")
        fake.chmod(0o755)
        return bin_dir

    def env_with_fake_grep(self, bin_dir):
        return {"PATH": f"{bin_dir}:{os.environ.get('PATH', '')}"}

    def test_unfiltered_swift_grep_error_fails_actual_guard(self):
        repo = self.make_adr006_fixture()
        bin_dir = self.write_fake_grep("#!/bin/bash\nexit 2\n")
        result = self.run_guard(repo, "adr-006.sh", self.env_with_fake_grep(bin_dir))
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("OK - code organisation", result.stdout)

    def test_filtered_swift_grep_error_fails_actual_guard(self):
        repo = self.make_adr006_fixture()
        marker = self.base / "filtered-swift-grep-failed"
        real_grep = shutil.which("grep")
        self.assertIsNotNone(real_grep)
        pattern = r'(\)|\]|[A-Za-z0-9_])![^=]'
        script = (
            "#!/bin/bash\n"
            'for arg in "$@"; do\n'
            f"  if [ \"$arg\" = {shlex.quote(pattern)} ]; then\n"
            f"    : > {shlex.quote(str(marker))}\n"
            "    exit 2\n"
            "  fi\n"
            "done\n"
            f"exec {shlex.quote(real_grep)} \"$@\"\n"
        )
        bin_dir = self.write_fake_grep(script)
        result = self.run_guard(repo, "adr-006.sh", self.env_with_fake_grep(bin_dir))
        self.assertTrue(marker.exists())
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("OK - code organisation", result.stdout)

    def test_filter_stage_error_fails_actual_guard(self):
        repo = self.make_adr006_fixture()
        marker = self.base / "filter-stage-failed"
        real_grep = shutil.which("grep")
        self.assertIsNotNone(real_grep)
        script = (
            "#!/bin/bash\n"
            'for arg in "$@"; do\n'
            '  case "$arg" in\n'
            "    -v|-vE)\n"
            f"      : > {shlex.quote(str(marker))}\n"
            "      exit 2\n"
            "      ;;\n"
            "  esac\n"
            "done\n"
            f"exec {shlex.quote(real_grep)} \"$@\"\n"
        )
        bin_dir = self.write_fake_grep(script)
        result = self.run_guard(repo, "adr-006.sh", self.env_with_fake_grep(bin_dir))
        self.assertTrue(marker.exists())
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("OK - code organisation", result.stdout)


class Adr009ScanTests(GuardFixtureSupport):
    def test_catches_em_dash_and_entities_in_last_spaced_file(self):
        repo = self.make_adr009_fixture()
        write_file(repo / "a entity.md", f"{MDASH_ENTITY}\n{MDASH_NUMERIC}\n")
        write_file(
            repo / "sub dir/z last file.txt",
            f"first\nbad {EM_DASH} here\n",
        )
        result = self.run_guard(repo, "adr-009.sh", {"MARINER_GUARD_BATCH_FILES": 1})
        self.assertNotEqual(result.returncode, 0)
        expected = (
            f"1:{MDASH_ENTITY}\n"
            f"2:{MDASH_NUMERIC}\n"
            f"2:bad {EM_DASH} here\n"
            "ERROR: em dash found (character or entity); use commas, colons, "
            "parentheses or -- instead\n"
        )
        self.assertEqual(result.stderr, expected)

    def test_default_batch_catches_last_spaced_file(self):
        repo = self.make_adr009_fixture()
        notes = repo / "notes"
        for index in range(300):
            write_file(notes / f"Note{index:03d}.txt", "plain\n")
        last = notes / "Z Last Note.txt"
        write_file(last, f"line\n{MDASH_ENTITY}\n")
        result = self.run_guard(repo, "adr-009.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(f"2:{MDASH_ENTITY}", result.stderr)

    def test_skips_binary_extensions_binary_content_and_pruned_trees(self):
        repo = self.make_adr009_fixture()
        for suffix in ("png", "jpg", "jpeg", "webp", "woff2", "pdf", "gif", "ico", "zip", "tar", "gz"):
            write_file(repo / f"asset.{suffix}", f"{EM_DASH}\n")
        write_file(repo / "binary.dat", f"x\x00y\n{EM_DASH}\n".encode("utf-8"), mode="wb")
        for directory in (".git", ".build", "DerivedData", "xcuserdata", "nested/DerivedData"):
            write_file(repo / directory / "ignored.txt", f"{EM_DASH}\n")
        result = self.run_guard(repo, "adr-009.sh", {"MARINER_GUARD_BATCH_FILES": 2})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("OK - documentation, ADR discipline, and typography intact", result.stdout)

    def test_grep_error_propagates(self):
        if hasattr(os, "geteuid") and os.geteuid() == 0:
            self.skipTest("root can read mode 000 files")
        repo = self.make_adr009_fixture()
        blocked = repo / "notes/unreadable.txt"
        write_file(blocked, "plain\n")
        blocked.chmod(0o000)
        self.addCleanup(lambda: blocked.chmod(0o644))
        result = self.run_guard(repo, "adr-009.sh", {"MARINER_GUARD_BATCH_FILES": 1})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("em dash scan failed", result.stderr)


if __name__ == "__main__":
    unittest.main()
