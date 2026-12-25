"""Exercise packaging decisions without Apple credentials or network access."""

from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "macos/package-release.sh"


class PackagingTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.env = {"PATH": f"{self.root}:/usr/bin:/bin", "TMPDIR": str(self.root)}
        # Stub every command that would touch an identity or submit a file.
        for name in ("build-app.sh", "codesign", "xcrun", "spctl", "ditto", "hdiutil", "plutil"):
            stub = self.root / name
            stub.write_text("""#!/bin/sh
set -eu
name=$(basename "$0")
echo "$name $*" >> calls
for last do :; done
case "$name ${1:-}" in
  'plutil -extract') echo "${NOTARY_RESULT:-Accepted}" ;;
  'hdiutil create'|'ditto -c') touch "$last" ;;
esac
""")
            stub.chmod(0o755)

    def package(self, expect_success, **values):
        run = subprocess.run(
            ["sh", str(SCRIPT)], cwd=self.root, env={**self.env, **values},
            text=True, capture_output=True,
        )
        self.assertEqual(run.returncode == 0, expect_success, run.stderr)
        self.assertEqual((self.root / "dist/SHA256SUMS-macOS.txt").exists(), expect_success)
        calls = self.root / "calls"
        return calls.read_text() if calls.exists() else ""

    def apple(self):
        key = self.root / "fixture.p8"
        key.write_text("test")
        return dict(MACOS_SIGNING_IDENTITY="Developer ID Application: Example",
                    APPLE_API_KEY_PATH=str(key), APPLE_API_KEY_ID="test", APPLE_API_ISSUER_ID="test")

    def test_device_build(self):
        log = self.package(True, APPLE_API_KEY_PATH="no-key-on-disk.p8")
        self.assertIn("hdiutil verify", log)
        self.assertNotIn("notarytool", log)

    def test_missing_credentials(self):
        self.assertEqual(self.package(False, REQUIRE_NOTARIZATION="1"), "")
        self.assertEqual(self.package(False, MACOS_SIGNING_IDENTITY="Developer ID Application: Example"), "")
        self.assertEqual(self.package(False, APPLE_API_KEY_ID="test"), "")

    def test_rejection(self):
        log = self.package(False, NOTARY_RESULT="Invalid", **self.apple())
        self.assertIn("notarytool submit", log)
        self.assertNotIn("stapler staple", log)
        self.assertNotIn("hdiutil create", log)

    def test_staple_app_before_both_archives(self):
        log = self.package(True, **self.apple())
        self.assertEqual(log.count("notarytool submit"), 2)
        self.assertEqual(log.count("stapler validate"), 2)
        app = log.index("stapler validate .build/release/Bridgey.app")
        self.assertLess(app, log.index("ditto .build/release/Bridgey.app"))
        self.assertLess(app, log.index("dist/Bridgey-macOS.zip"))
        self.assertIn("stapler validate dist/Bridgey-macOS.dmg", log)
        self.assertEqual(log.count("spctl --assess"), 2)


if __name__ == "__main__":
    unittest.main()
