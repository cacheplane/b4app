"""The manual cleanup command may touch only the supplied, disposable native threads."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "archive-test-threads.py"
FIRST = "0194c750-c2aa-71f4-91ee-000000000001"
SECOND = "0194c750-c2aa-71f4-91ee-000000000002"
CURRENT = "0194c750-c2aa-71f4-91ee-000000000003"


class ArchiveTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        self.log = self.home / "calls"
        self.cli = self.home / "codex"
        self.cli.write_text("""#!/bin/sh
printf '%s\\n' "$*" >> "$CODEX_HOME/calls"
if [ "$2" = "$FAIL_ID" ]; then
    echo "private runtime output" >&2
    exit 1
fi
""")
        self.cli.chmod(0o755)

    def invoke(self, *args, fail_id=""):
        env = dict(PATH=str(self.home), HOME=str(self.home), CODEX_HOME=str(self.home),
                   CODEX_THREAD_ID=CURRENT, FAIL_ID=fail_id)
        return subprocess.run([sys.executable, str(SCRIPT), *args], env=env,
                              text=True, capture_output=True, timeout=10)

    def test_archives_only_explicit_ids_once_in_the_same_home(self):
        result = self.invoke("--created-id", FIRST, "--created-id", SECOND, "--created-id", FIRST)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.log.read_text().splitlines(), [f"archive {FIRST}", f"archive {SECOND}"])

    def test_validates_every_id_before_archiving_any(self):
        for value in ["", "Maple", "../test", FIRST.replace("-", ""), CURRENT.upper(), CURRENT]:
            with self.subTest(value=value):
                result = self.invoke("--created-id", FIRST, "--created-id", value)
                self.assertEqual(result.returncode, 2)
                self.assertIn("error:", result.stderr)
                self.assertFalse(self.log.exists())

    def test_no_implicit_target(self):
        result = self.invoke()
        self.assertEqual(result.returncode, 2)
        self.assertIn("--created-id", result.stderr)
        self.assertFalse(self.log.exists())

    def test_reports_failure_and_still_attempts_remaining_ids(self):
        result = self.invoke("--created-id", FIRST, "--created-id", SECOND, fail_id=FIRST)
        self.assertEqual(result.returncode, 1)
        self.assertIn(FIRST, result.stderr)
        self.assertNotIn("private runtime output", result.stderr + result.stdout)
        self.assertEqual(self.log.read_text().splitlines(), [f"archive {FIRST}", f"archive {SECOND}"])

    def test_missing_executable_is_a_cleanup_failure(self):
        self.cli.unlink()
        result = self.invoke("--created-id", FIRST)
        self.assertEqual(result.returncode, 1)
        self.assertIn(FIRST, result.stderr)
        self.assertNotIn("Traceback", result.stderr)
