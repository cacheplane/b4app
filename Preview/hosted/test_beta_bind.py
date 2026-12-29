import contextlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import uuid
import beta


class Binding(unittest.TestCase):
    def test_once_only_for_the_invited_owners_first_backup(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            org, owner, project = [str(uuid.uuid4()) for _ in range(3)]
            (folder / "identity").write_text(json.dumps([org, owner]))
            with (
                patch("beta.tunnel", return_value=contextlib.nullcontext("55111")),
                patch("beta.sql", return_value="") as sql,
            ):
                with self.assertRaises(ValueError):
                    beta.bind(folder, [], "host", "pw", project)
                self.assertFalse((folder / "binding").exists())
                for part in [
                    org,
                    owner,
                    project,
                    "generation=1",
                    "NOT p.preview",
                    "revoked_at IS NULL",
                ]:
                    self.assertIn(part, sql.call_args.args[1])
                sql.return_value = "1"
                beta.bind(folder, [], "host", "pw", project)
                with self.assertRaises(ValueError):
                    beta.bind(folder, [], "host", "pw", str(uuid.uuid4()))
                self.assertEqual((folder / "binding").read_text(), project)
                self.assertEqual(sql.call_count, 2)
