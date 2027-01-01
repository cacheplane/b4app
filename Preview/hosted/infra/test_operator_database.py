"""A dedicated, Unix-socket-only PostgreSQL, independent of all other tests."""

from datetime import datetime, timezone
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from infra import operator_access
from infra.test_operator_access import DATA, IMAGE, NAME, ORG, OWNER, project

HERE = Path(__file__).resolve().parent
BIN = HERE.parents[2] / ".build/postgres/bin"


@unittest.skipUnless(
    os.getenv("B4_OPERATOR_TEST") == "local-only",
    "Opt in to a private PostgreSQL 17 with B4_OPERATOR_TEST=local-only",
)
class OperatorDatabaseTests(unittest.TestCase):
    def test_single_trial(self):
        # Every client uses this fresh directory. No TCP, external account or
        # caller-provided PG settings, even on a shared CI runner.
        with TemporaryDirectory(dir="/tmp", prefix="b4operator-") as tmp:
            folder = Path(tmp).resolve()
            data = folder / "data"
            env = {"PATH": os.environ["PATH"], "HOME": str(folder), "LC_ALL": "C"}

            if client := os.getenv("B4_BETA_PG_BIN"):
                psql = Path(client) / "psql"
                self.assertTrue(psql.is_absolute())
                version = subprocess.check_output(
                    [psql, "--version"], env=env, text=True
                )
                self.assertIn("PostgreSQL) 17.", version)
                env["B4_TEST_PSQL"] = str(psql)

            def pg(binary, *args):
                subprocess.run(
                    [BIN / binary, "-D", data, *args],
                    env=env,
                    check=True,
                    stdout=subprocess.DEVNULL,
                    timeout=30,
                )

            pg("initdb", "-U", "postgres", "--auth=trust", "-E", "UTF8", "--locale=C")
            (data / "pg_hba.conf").write_text(
                "local all b4preview_worker scram-sha-256\n"
                "local all postgres,b4hub_owner trust\n"
            )
            with (data / "postgresql.conf").open("a") as config:
                config.write(
                    f"\nlisten_addresses=''\nunix_socket_directories='{folder}'\nport=5432\n"
                )
            pg("pg_ctl", "-l", folder / "server.log", "-w", "start")
            try:
                prepared = operator_access.prepare(NAME, DATA, IMAGE, ORG, OWNER)
                files = project(datetime.now(timezone.utc))
                self.assertEqual(prepared["install.sql"], files["install.sql"])
                grant = json.loads(files["grant.json"])
                operator = operator_access.render(NAME, DATA, IMAGE, grant)
                subprocess.run(
                    ["node", HERE / "test_operator_database.mjs"],
                    env=env,
                    check=True,
                    timeout=45,
                    input=json.dumps(
                        dict(
                            files=files | operator,
                            grant=grant,
                            host=DATA["databaseHost"],
                            socket=str(folder),
                        )
                    ).encode(),
                )
            finally:
                pg("pg_ctl", "-m", "fast", "-w", "stop")
