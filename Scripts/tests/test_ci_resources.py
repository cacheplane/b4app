import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

DRIVER = Path(__file__).resolve().parents[1] / "ci_resources.py"


class Resources(unittest.TestCase):
    def test_preserves_output_and_exit_without_printing_arguments(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "summary"
            for status in (0, 7, -15):
                code = "import os, sys; print('ok', flush=True); "
                code += "os.kill(os.getpid(), 15)" if status < 0 else f"sys.exit({status})"
                p = subprocess.run([sys.executable, str(DRIVER), "Test", sys.executable, "-c", code,
                                    "argument-with-spaces and $symbols"],
                                   env=dict(os.environ, GITHUB_STEP_SUMMARY=str(path)),
                                   capture_output=True, text=True)
                self.assertEqual(p.returncode, status if status >= 0 else 143)
                self.assertEqual(p.stdout.splitlines()[0], "ok")
                row = json.loads(p.stdout.split("CI resources ")[1])
                self.assertEqual(row["exit_code"], status)
                self.assertGreater(row["peak_rss_mib"], 0)
                self.assertGreaterEqual(row["cpu_seconds"], 0)
                self.assertGreater(row["wall_seconds"], 0)
                self.assertNotIn("argument-with-spaces", p.stdout + path.read_text())
            self.assertEqual(path.read_text().count("MiB peak RSS"), 3)
