"""Check license copies without building or signing an app."""

import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from package_notices import ROOT, collect  # noqa: E402


class PackageNoticesTests(unittest.TestCase):
    def test_hub_docker_context_has_the_same_license(self):
        self.assertEqual((ROOT / "LICENSE").read_bytes(), (ROOT / "Hub/LICENSE").read_bytes())

    def test_packaged_notices(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            resources = root / "Agent Workspace.app/Contents/Resources"
            resources.mkdir(parents=True)
            (resources / "LICENSE").write_bytes(b"MIT")
            (root / "LICENSE").write_bytes(b"MIT")
            (root / "Packaging").mkdir()
            (root / "Packaging/PostgreSQL.txt").write_bytes(b"postgres")
            (root / "Package.resolved").write_text(json.dumps({"pins": [
                {"identity": "swift-nio"}, {"identity": "swift-subprocess"},
            ]}))
            files = {
                "swift-nio/LICENSE.txt": b"nio",
                "swift-nio/NOTICE.txt": b"attribution",
                "swift-nio/Sources/CNIOLLHTTP/LICENSE": b"llhttp",
                "swift-subprocess/LICENSE": b"subprocess",
            }
            for name, contents in {**files, "obsolete/LICENSE": b"old"}.items():
                path = root / "checkouts" / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(contents)
            collect(root / "checkouts", resources, root)
            notices = resources / "Notices"
            self.assertEqual({str(p.relative_to(notices)): p.read_bytes()
                              for p in notices.rglob("*") if p.is_file()},
                             {**files, "PostgreSQL.txt": b"postgres"})
