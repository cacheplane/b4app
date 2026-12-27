"""Exercise registry failover, readiness and failure propagation without pulling an image."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "ci-postgres.sh"


class HubPostgres(unittest.TestCase):
    def drive(self, failure=""):
        with tempfile.TemporaryDirectory() as tmp:
            stub = Path(tmp) / "docker"
            stub.write_text("""#!/bin/sh
echo "$*" >> "$CALLS"
case "$1:$FAILURE:$2" in
  pull:primary:public.*|pull:both:*|run:launch:*|exec:unready:*) exit 1 ;;
esac
""")
            stub.chmod(0o755)
            sleep = Path(tmp) / "sleep"
            sleep.write_text("#!/bin/sh\nexit 0\n")
            sleep.chmod(0o755)
            calls = Path(tmp) / "calls"
            env = dict(os.environ, PATH=tmp + os.pathsep + os.environ["PATH"],
                       FAILURE=failure, CALLS=str(calls))
            proc = subprocess.run(["bash", str(SCRIPT)], env=env, capture_output=True)
            return proc.returncode, calls.read_text().splitlines()

    def test_primary_only(self):
        rc, calls = self.drive()
        self.assertEqual(rc, 0)
        self.assertEqual(calls[0], "pull public.ecr.aws/docker/library/postgres:17")
        self.assertIn("127.0.0.1:5432:5432", calls[1])
        self.assertTrue(calls[1].endswith("public.ecr.aws/docker/library/postgres:17"))
        self.assertIn("pg_isready", calls[2])

    def test_quota_falls_back_to_official_image(self):
        rc, calls = self.drive("primary")
        self.assertEqual(rc, 0)
        self.assertEqual(calls[1], "pull docker.io/library/postgres:17")
        self.assertTrue(calls[2].endswith("docker.io/library/postgres:17"))

    def test_exhausted_pulls_and_bad_launch_fail(self):
        rc, calls = self.drive("both")
        self.assertNotEqual(rc, 0)
        self.assertEqual(len(calls), 2)
        self.assertNotEqual(self.drive("launch")[0], 0)

    def test_temporary_socket_server_is_not_ready(self):
        rc, calls = self.drive("unready")
        self.assertNotEqual(rc, 0)
        self.assertEqual(len(calls), 52)
        self.assertIn("-h 127.0.0.1", calls[-1])
