"""Private, offline artifacts for the single v2 project trial."""

from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timezone
from io import StringIO
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from infra import operator_access as operator
from infra.test_integration import DATA, IMAGE, NAME, ORG, OWNER
from stack import ACCOUNT, REGION
import window


def project(now):
    return window.render(
        DATA,
        ORG,
        OWNER,
        str(uuid4()),
        "sha256:" + "a" * 64,
        now,
        project=str(uuid4()),
        report=window.REPORT,
        max_submissions=1,
    )


class OperatorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.window = project(datetime(2026, 12, 31, 23, 45, tzinfo=timezone.utc))
        cls.grant = json.loads(cls.window["grant.json"])
        cls.files = operator.render(NAME, DATA, IMAGE, cls.grant)

    def test_preparation_requires_no_offer_project_workspace_builder_or_report(self):
        with (
            patch.object(window, "render", side_effect=AssertionError),
            patch.object(window, "uuid4", side_effect=AssertionError),
        ):
            files = operator.prepare(NAME, DATA, IMAGE, ORG, OWNER)
        self.assertEqual(
            files,
            {
                "operator.json": self.files["operator.json"],
                "install.sql": self.window["install.sql"],
            },
        )
        self.assertNotIn("CREATE ROLE", files["install.sql"])
        self.assertNotIn("INSERT INTO b4beta.offer", files["install.sql"])
        for org, owner in (
            (ORG + "'; --", OWNER),
            (ORG, OWNER + "'"),
            (ORG, "00000000-0000-0000-0000-000000000000"),
        ):
            with self.assertRaises(ValueError):
                operator.prepare(NAME, DATA, IMAGE, org, owner)

    def test_disabled_ephemeral_tunnel_only(self):
        body = json.loads(self.files["operator.json"])
        self.assertEqual(body["Parameters"]["EnableOperator"]["Default"], "disabled")
        self.assertEqual(
            body["Conditions"]["Enabled"]["Fn::And"],
            [
                {"Fn::Equals": [{"Ref": key}, value]}
                for key, value in (
                    ("EnableOperator", "enabled"),
                    ("AWS::AccountId", ACCOUNT),
                    ("AWS::Region", REGION),
                )
            ],
        )
        items = body["Resources"]
        self.assertEqual(
            set(items),
            {"OperatorGroup", "DatabaseIngress", "Task", "TransportRole", "PullRole"},
        )
        for item in [*items.values(), *body["Outputs"].values()]:
            self.assertEqual(item["Condition"], "Enabled")
        task = items["Task"]["Properties"]
        self.assertEqual(task["RuntimePlatform"]["CpuArchitecture"], "ARM64")
        self.assertEqual(task["RequiresCompatibilities"], ["FARGATE"])
        self.assertEqual(task["ExecutionRoleArn"], {"Fn::GetAtt": ["PullRole", "Arn"]})
        self.assertEqual(task["TaskRoleArn"], {"Fn::GetAtt": ["TransportRole", "Arn"]})
        (container,) = task["ContainerDefinitions"]
        self.assertEqual(container["Image"], IMAGE)
        self.assertEqual(container["EntryPoint"], ["/usr/bin/sleep", "900"])
        for name in (
            "PortMappings",
            "Secrets",
            "Environment",
            "MountPoints",
            "Command",
        ):
            self.assertNotIn(name, container)
        group = items["OperatorGroup"]["Properties"]
        self.assertEqual(group["SecurityGroupIngress"], [])
        self.assertEqual(group["VpcId"], DATA["vpc"])
        self.assertEqual(
            group["SecurityGroupEgress"],
            [
                dict(IpProtocol="tcp", FromPort=443, ToPort=443, CidrIp="0.0.0.0/0"),
                dict(
                    IpProtocol="tcp",
                    FromPort=5432,
                    ToPort=5432,
                    DestinationSecurityGroupId=DATA["databaseSecurityGroup"],
                ),
            ],
        )
        ingress = items["DatabaseIngress"]["Properties"]
        self.assertEqual(ingress["GroupId"], DATA["databaseSecurityGroup"])
        self.assertEqual(ingress["SourceSecurityGroupId"], {"Ref": "OperatorGroup"})
        self.assertEqual((ingress["FromPort"], ingress["ToPort"]), (5432, 5432))
        for role in ("PullRole", "TransportRole"):
            props = items[role]["Properties"]
            self.assertEqual(
                props["PermissionsBoundary"],
                f"arn:aws:iam::{ACCOUNT}:policy/b4hub-test-boundary",
            )
            self.assertNotIn("ManagedPolicyArns", props)
            (policy,) = props["Policies"]
            statements = policy["PolicyDocument"]["Statement"]
            if role == "TransportRole":
                (channels,) = statements
                self.assertEqual(
                    set(channels["Action"]),
                    {
                        f"ssmmessages:{verb}{channel}Channel"
                        for verb in ("Create", "Open")
                        for channel in ("Data", "Control")
                    },
                )
            else:
                login, layers = statements
                self.assertEqual(login["Action"], "ecr:GetAuthorizationToken")
                self.assertEqual(
                    layers["Resource"],
                    f"arn:aws:ecr:{REGION}:{ACCOUNT}:repository/b4hub",
                )
                self.assertEqual(
                    set(layers["Action"]),
                    {
                        "ecr:BatchCheckLayerAvailability",
                        "ecr:BatchGetImage",
                        "ecr:GetDownloadUrlForLayer",
                    },
                )
        for forbidden in (
            "secret",
            "apple",
            "master",
            "database-url",
            "kms:",
            "s3:",
            "b4hub-test-task-exec",
        ):
            self.assertNotIn(forbidden, self.files["operator.json"].lower())

    def test_login_and_revocation_address_exact_grant_without_stored_password(self):
        self.assertEqual(
            set(self.files), {"operator.json", "login.sql", "revoke.sql", "verify.sql"}
        )
        for file in ("login.sql", "revoke.sql", "verify.sql"):
            sql = self.files[file]
            self.assertTrue(
                sql.startswith(self.window["close.sql"].split("DO $close$")[0])
            )
            for name in (
                "id",
                "project",
                "org",
                "owner",
                "workspace",
                "tree",
                "baseline",
                "recipe",
                "image",
                "expiresAt",
            ):
                self.assertIn("'" + self.grant[name] + "'", sql)
            self.assertIn("worker_oid", sql)
            self.assertNotRegex(
                sql, r"PASSWORD '|DROP ROLE|DELETE FROM|pg_terminate_backend"
            )
            self.assertTrue(sql.endswith("COMMIT;\n"))
        login = self.files["login.sql"]
        self.assertLess(
            login.index("Unsafe beta worker role"),
            login.index(r"\password b4preview_worker"),
        )
        self.assertIn("VALID UNTIL '2027-01-01T01:30:00.000Z'", login)
        self.assertIn("NOLOGIN PASSWORD NULL", self.files["revoke.sql"])
        self.assertIn("pg_stat_activity", self.files["verify.sql"])

    def test_invalid_or_untrusted_literals_are_refused(self):
        for inventory in (
            DATA | {"cluster": "prod"},
            DATA | {"databaseHost": "malicious"},
            DATA | {"databaseReference": "unknown"},
        ):
            with self.assertRaises(ValueError):
                operator.render(NAME, inventory, IMAGE, self.grant)
        for image in (DATA["image"], "latest", IMAGE + "bad"):
            with self.assertRaises(ValueError):
                operator.render(NAME, DATA, image, self.grant)
        for key in (
            "id",
            "project",
            "owner",
            "org",
            "workspace",
            "tree",
            "image",
            "baseline",
            "recipe",
            "expiresAt",
        ):
            with self.subTest(key=key), self.assertRaises(ValueError):
                operator.render(
                    NAME, DATA, IMAGE, self.grant | {key: self.grant[key] + "'; --"}
                )
        for changes in (
            {"offer": window.TERMS},
            {"project": self.grant["id"]},
            {"editable": ["src/app/a'/index.ts"]},
            {"maxSubmissions": True},
        ):
            with self.assertRaises(ValueError):
                operator.render(NAME, DATA, IMAGE, self.grant | changes)

    def test_cli_private_output_no_echo_or_overwrite(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            inv, grant, out = root / "inventory", root / "grant", root / "operator"
            inv.write_text(json.dumps(DATA))
            grant.write_text(json.dumps(self.grant))
            args = ["access", NAME, str(inv), IMAGE, str(grant), str(out)]
            log = StringIO()
            with redirect_stdout(log), redirect_stderr(log):
                first = root / "before"
                self.assertEqual(
                    operator.main(
                        ["prepare", NAME, str(inv), IMAGE, ORG, OWNER, str(first)]
                    ),
                    0,
                )
                self.assertEqual(
                    {f.name for f in first.iterdir()}, {"operator.json", "install.sql"}
                )
                self.assertEqual(
                    (first / "install.sql").read_text(), self.window["install.sql"]
                )
                self.assertEqual(operator.main(args), 0)
                self.assertEqual(operator.main(args), 1)
                self.assertEqual(operator.main(args[:-1] + ["relative"]), 1)
                grant.write_text('{"id":"other",' + json.dumps(self.grant)[1:])
                self.assertEqual(operator.main(args[:-1] + [str(root / "second")]), 1)
            self.assertFalse((root / "second").exists())
            self.assertEqual(out.stat().st_mode & 0o777, 0o700)
            for path in out.iterdir():
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                self.assertEqual(path.read_text(), self.files[path.name])
            for word in (ORG, OWNER, IMAGE, DATA["databaseHost"], "ALTER ROLE"):
                self.assertNotIn(word, log.getvalue())
