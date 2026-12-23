"""Exercise the same CLI used by CI, dispatch and scheduled releases."""

import subprocess
import sys
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("release-version.py")


def run(tags, *args):
    return subprocess.run(
        [sys.executable, str(SCRIPT), *args],
        input="".join(f"v{tag}\n" for tag in tags),
        text=True,
        capture_output=True,
        check=False,
    )


class ReleaseVersionTests(unittest.TestCase):
    def test_precedence(self):
        ordered = [
            "1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta",
            "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11",
            "1.0.0-rc.1", "1.0.0", "1.0.10", "1.1.0", "2.0.0",
        ]
        for low, high in zip(ordered, ordered[1:]):
            with self.subTest(low=low, high=high):
                self.assertEqual(run([low], "--check", high).returncode, 0)
                self.assertNotEqual(run([high], "--check", low).returncode, 0)

    def test_build_metadata_cannot_advance_a_release(self):
        self.assertNotEqual(run(["1.0.0+a"], "--check", "1.0.0+b").returncode, 0)

    def test_image_tag_constraints(self):
        for version in ["2.0.0+build", "2.0.0-" + "x" * 119]:
            self.assertNotEqual(run([], "--check", version).returncode, 0)
        self.assertEqual(run(["1.0.0+build"], "--check", "1.0.1").returncode, 0)

    def test_latest_and_dispatch_base(self):
        tags = ["1.0.0", "1.0.0-rc.1", "0.9.9"]
        self.assertEqual(run(tags).stdout.strip(), "1.0.0")
        self.assertEqual(run(tags, "--include", "1.1.0").stdout.strip(), "1.1.0")
        self.assertEqual(run([], "--check", "0.1.0").returncode, 0)

    def test_invalid_input_fails_closed(self):
        for bad in ["1.01.0", "1.0.0-01", "1.0.0-a..b", "1.0.0+"]:
            self.assertNotEqual(run([bad]).returncode, 0)
            self.assertNotEqual(run([], "--check", bad).returncode, 0)


if __name__ == "__main__":
    unittest.main()
