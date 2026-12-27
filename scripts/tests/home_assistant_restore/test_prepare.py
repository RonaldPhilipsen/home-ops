"""Tests of the prepare step of the Home Assistant restore test."""

from pathlib import Path
import sys
import unittest

APP = Path(__file__).parents[3] / "kubernetes/apps/home-assistant-restore/restore-test/app"
sys.path.insert(0, str(APP / "resources"))

import prepare  # noqa: E402


class VersionTest(unittest.TestCase):
    def test_older_image_names_both_versions(self):
        with self.assertRaisesRegex(SystemExit, "2026.12.4.*2026.12.3"):
            prepare.check_version(backup="2026.12.4", image="2026.12.3")

    def test_same_and_newer_image_pass(self):
        prepare.check_version(backup="2026.12.3", image="2026.12.3")
        prepare.check_version(backup="2026.12.3", image="2027.1.0")

    def test_beta_is_older_than_its_release(self):
        prepare.check_version(backup="2027.1.0b3", image="2027.1.0")
        with self.assertRaises(SystemExit):
            prepare.check_version(backup="2027.1.0", image="2027.1.0b3")


if __name__ == "__main__":
    unittest.main()
