"""Exercise window preparation with synthetic identifiers. Never connect."""

from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timezone
from io import StringIO
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from uuid import UUID, uuid4

from infra.test_worker import INVENTORY
import window

ORG, OWNER, WORKSPACE = (str(uuid4()) for _ in range(3))
BUILDER = "sha256:" + "b" * 64
NOW = datetime(2026, 12, 30, 23, 45, 0, 123456, tzinfo=timezone.utc)


def render(**changes):
    inputs = dict(
        inventory=INVENTORY,
        org=ORG,
        owner=OWNER,
        workspace=WORKSPACE,
        builder=BUILDER,
        now=NOW,
    )
    return window.render(**(inputs | changes))


class WindowTests(unittest.TestCase):
    def test_one_unbound_reviewed_window_matches_supervisor(self):
        grant = json.loads(render()["grant.json"])
        report = json.loads(window.REPORT.read_text())
        self.assertEqual(UUID(grant["id"]).version, 4)
        self.assertNotEqual(grant["id"], json.loads(render()["grant.json"])["id"])
        self.assertEqual(
            grant,
            dict(
                id=grant["id"],
                project=grant["id"],
                org=ORG,
                owner=OWNER,
                workspace=WORKSPACE,
                image=BUILDER,
                tree=report["treeSha256"],
                baseline=report["stageSha256"],
                offer="b4run-us-release-notes-v1",
                editable=["src/app/release-notes/index.ts"],
                expiresAt="2026-12-31T00:30:00.123Z",
                paused=False,
                maxSubmissions=2,
                maxActiveServers=2,
                spend=dict(
                    maxCents=30, submissionCents=5, hourlyCents=10, maxMinutes=30
                ),
            ),
        )

    def test_transaction_guards_and_one_way_binding(self):
        files = render()
        grant = json.loads(files["grant.json"])
        opening, closing = files["open.sql"], files["close.sql"]
        for sql in (files["install.sql"], opening, closing):
            for check in (
                r"\set ON_ERROR_STOP on",
                "BEGIN;",
                "SET LOCAL search_path = pg_catalog;",
                "SET LOCAL b4beta.connected_host = :'HOST';",
                INVENTORY["databaseHost"],
                "inet_server_port() IS DISTINCT FROM 5432",
                "pg_stat_ssl",
                "current_database() <> 'b4hub'",
                "session_user <> 'b4hub_owner'",
                "current_user <> 'b4hub_owner'",
                "pg_get_userbyid(datdba) = current_user",
                "pg_get_userbyid(relowner) = current_user AND relrowsecurity AND relforcerowsecurity",
                f"SET LOCAL b4hub.org_id = '{ORG}';",
                "COMMIT;",
            ):
                self.assertIn(check, sql)
            self.assertEqual(sql.count("\nBEGIN;\n"), 1)
            self.assertEqual(sql.count("\nCOMMIT;\n"), 1)
            self.assertTrue(sql.endswith("\nCOMMIT;\n"))
        for sql in (opening, closing):
            for key in ("id", "owner", "org", "tree", "offer", "expiresAt"):
                self.assertIn("'" + grant[key] + "'", sql)
            self.assertNotRegex(
                sql.upper(),
                r"ON CONFLICT|DELETE FROM|TRUNCATE TABLE|PASSWORD|ALTER ROLE|GRANT ALL",
            )
            self.assertNotIn(WORKSPACE, sql)
        self.assertLess(
            opening.index("u.deleted_at IS NULL"), opening.index("CREATE ROLE")
        )
        self.assertIn("NOT o.personal AND o.owner_user_id IS NULL", opening)
        for guarded in (files["install.sql"], opening):
            self.assertIn("u.suspended_at IS NULL", guarded)
            self.assertIn("o.suspended_at IS NULL", guarded)
        self.assertNotIn("suspended_at", closing)
        self.assertNotIn("IF NOT EXISTS (SELECT 1 FROM pg_roles", opening)
        self.assertIn("CREATE ROLE b4preview_worker NOLOGIN;", opening)
        self.assertIn("GRANT SELECT ON b4beta.binding TO b4preview_worker;", opening)
        self.assertNotIn("ON b4beta.offer TO", opening)
        self.assertIn("r.rolbypassrls", opening)
        self.assertIn("UPDATE (preview_state)", opening)
        self.assertIn("deadline <= clock_timestamp()", opening)
        self.assertEqual(opening.count("INSERT INTO b4beta.offer"), 1)
        self.assertNotIn("UPDATE b4beta.offer", opening)
        self.assertIn("UPDATE b4beta.offer SET closed = true", closing)
        self.assertNotRegex(closing, "INSERT|CREATE ROLE|GRANT |public.users")

    def test_install_is_guarded_before_either_migration_and_stands_alone(self):
        install = render()["install.sql"]
        before, after = install.split("CREATE SCHEMA b4projects;")
        self.assertIn("$target$;", before)
        self.assertIn("u.deleted_at IS NULL", before)
        self.assertIn("NOT o.personal AND o.owner_user_id IS NULL", before)
        self.assertIn("nspname IN ('b4projects', 'b4beta')", before)
        self.assertIn("rolname = 'b4preview_worker'", before)
        self.assertIn("$fresh$;", before)
        self.assertNotIn("'b4beta.offer'::regclass", before)
        self.assertIn("CREATE SCHEMA IF NOT EXISTS b4beta;", after)
        self.assertIn("CREATE OR REPLACE VIEW b4beta.binding", after)
        self.assertLess(
            after.index("CREATE TABLE IF NOT EXISTS b4beta.offer"),
            after.index("DO $policy$"),
        )
        self.assertNotRegex(
            install, r"\\i|\\connect|CREATE ROLE|INSERT INTO b4beta\.offer"
        )

    def test_changed_migration_cannot_commit_outside_the_guard(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("schema.sql", "beta-offer.sql"):
                (root / name).write_bytes((window.HUB / name).read_bytes())
            with patch.object(window, "HUB", root):
                for name in ("schema.sql", "beta-offer.sql"):
                    path = root / name
                    source = path.read_bytes()
                    path.write_bytes(b"COMMIT;\n" + source)
                    with self.assertRaises(ValueError):
                        render()
                    path.write_bytes(source)

    def test_wrong_target_or_untrusted_literal_is_refused(self):
        for changes in (
            dict(account="000000000000"),
            dict(cluster="b4hub-prod"),
            dict(databaseHost=INVENTORY["databaseHost"].replace("-test", "-prod")),
            dict(databaseHost=INVENTORY["databaseHost"] + "'; --"),
        ):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                render(inventory=INVENTORY | changes)
        for changes in (
            dict(owner=OWNER + "'; --"),
            dict(org=str(UUID(int=0))),
            dict(workspace="../elsewhere"),
            dict(owner=OWNER.replace("-", "")),
            dict(builder="latest"),
            dict(builder=BUILDER + "\n"),
            dict(now=NOW.replace(tzinfo=None)),
        ):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                render(**changes)

    def test_report_must_be_regular_unambiguous_and_reviewed(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "report.json"
            report = json.loads(window.REPORT.read_text())
            path.symlink_to(window.REPORT)
            with patch.object(window, "REPORT", path):
                with self.assertRaises(ValueError):
                    render()
                path.unlink()
                for bad in (
                    json.dumps(report | dict(auth=False)),
                    json.dumps(report | dict(files=[])),
                    json.dumps(report | dict(treeSha256="'; --")),
                    '{"auth":true,' + json.dumps(report)[1:],
                ):
                    path.write_text(bad)
                    with self.assertRaises(ValueError):
                        render()

    def test_private_files_are_never_overwritten_or_echoed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            inventory = root / "input.json"
            inventory.write_text(json.dumps(INVENTORY))
            args = [
                "--inventory",
                str(inventory),
                "--org",
                ORG,
                "--owner",
                OWNER,
                "--workspace",
                WORKSPACE,
                "--builder",
                BUILDER,
                "--out",
            ]
            out = root / "window"
            log = StringIO()
            with redirect_stdout(log), redirect_stderr(log):
                self.assertEqual(window.main(args + [str(out)]), 0)
                self.assertEqual(out.stat().st_mode & 0o777, 0o700)
                self.assertEqual(
                    {p.name for p in out.iterdir()},
                    {"grant.json", "install.sql", "open.sql", "close.sql"},
                )
                for path in out.iterdir():
                    self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                original = (out / "grant.json").read_bytes()
                link = root / "link"
                link.symlink_to(out)
                for bad in (str(out), str(link), "relative"):
                    self.assertEqual(window.main(args + [bad]), 1)
                self.assertEqual((out / "grant.json").read_bytes(), original)
            for value in (
                ORG,
                OWNER,
                WORKSPACE,
                BUILDER,
                INVENTORY["databaseHost"],
                "INSERT",
            ):
                self.assertNotIn(value, log.getvalue())

    def test_project_window_uses_reviewed_compiler_and_exact_budget(self):
        project = str(uuid4())
        for limit in (1, 2):
            files = render(project=project, report=window.REPORT, max_submissions=limit)
            grant = json.loads(files["grant.json"])
            self.assertEqual(grant["offer"], "b4run-us-project-v2")
            self.assertEqual(grant["project"], project)
            self.assertNotEqual(grant["id"], project)
            self.assertEqual(
                grant["recipe"], json.loads(window.REPORT.read_text())["recipeSha256"]
            )
            self.assertEqual(grant["maxSubmissions"], limit)
            self.assertEqual(grant["spend"]["maxCents"], limit * 15)
            self.assertEqual(
                grant["editable"],
                [
                    "src/app/hello/index.ts",
                    "src/app/ops/triage_today/index.ts",
                    window.EDIT,
                ],
            )
            sql = files["open.sql"]
            for name in (
                "offer",
                "project",
                "id",
                "workspace",
                "image",
                "recipe",
                "tree",
                "baseline",
            ):
                self.assertIn("'" + grant[name] + "'", sql)
            self.assertIn("'" + window.EDIT + "'", sql)
            self.assertIn("max_submissions", sql)
            self.assertIn("worker_oid", sql)
            self.assertIn("approved_project_id = '" + project + "'", files["close.sql"])
            self.assertNotIn("INSERT INTO b4beta.offer", files["install.sql"])

    def test_project_window_rejects_ambiguous_or_injected_policy(self):
        opts = dict(project=str(uuid4()), report=window.REPORT, max_submissions=1)
        for change in (
            {"project": None},
            {"project": "'; --"},
            {"report": None},
            {"max_submissions": True},
            {"max_submissions": 0},
            {"max_submissions": 3},
        ):
            with self.assertRaises(ValueError):
                render(**(opts | change))
        report = json.loads(window.REPORT.read_text())
        review = dict(
            offer="b4run-us-project-v2",
            tree=report["treeSha256"],
            baseline=report["stageSha256"],
            recipe=report["recipeSha256"],
            editable=[window.EDIT],
        )
        for change in (
            {"editable": ["src/app/a'/index.ts"]},
            {"editable": []},
            {"recipe": "no"},
            {"offer": "not-reviewed"},
            {"extra": "unexpected"},
        ):
            with (
                patch.object(window.subprocess, "run") as run,
                self.assertRaises(ValueError),
            ):
                run.return_value.stdout = json.dumps(review | change)
                render(**opts)
