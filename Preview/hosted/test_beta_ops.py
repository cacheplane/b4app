"""Offline, fail-closed checks for the existing Hub and the attended trial."""

import io
import json
from datetime import datetime, timedelta, timezone
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import Mock, patch
from uuid import uuid4

import beta_ops as ops
import pilot
from stack import ACCOUNT, REGION, PURPOSE

NOW = datetime(2026, 12, 30, 18, tzinfo=timezone.utc)
NAME = "b4-preview-abcdef123456"


class HubTests(unittest.TestCase):
    def setUp(self):
        self.ecs = Mock()
        self.ecs.meta.region_name = REGION
        self.service = dict(
            serviceName="b4hub-test-hub",
            clusterArn=f"arn:aws:ecs:{REGION}:{ACCOUNT}:cluster/b4hub-test",
            status="ACTIVE",
            runningCount=1,
            desiredCount=1,
            pendingCount=0,
        )
        self.ecs.describe_services.return_value = dict(
            services=[self.service], failures=[]
        )
        self.svc = {"ecs": self.ecs}.__getitem__
        self.enterContext(patch.object(pilot, "session", return_value=self.svc))
        self.verify = self.enterContext(patch.object(ops.hub_recovery, "verify"))
        self.https = self.enterContext(patch.object(ops.http.client, "HTTPSConnection"))
        self.reply = self.https.return_value.getresponse.return_value
        self.reply.status = 200
        self.reply.read.return_value = (
            b'{"ok":true,"migrations":"current","relay":"ok","instances":"ok"}'
        )

    def test_existing_beta_only_and_latest_due_scheduled_day(self):
        for now, day in (
            (NOW, NOW.date()),
            (NOW - timedelta(seconds=1), (NOW - timedelta(days=1)).date()),
        ):
            report = ops.check("hub", now)
            self.assertEqual(report["alerts"], {})
            self.https.assert_called_with("hub.test.b4.run", timeout=10)
            self.ecs.describe_services.assert_called_with(
                cluster="b4hub-test", services=["b4hub-test-hub"]
            )
            session, environment, selected = self.verify.call_args.args
            self.assertEqual((environment, selected), ("test", day))
            with self.assertRaises(ValueError):
                session.client("backup", region_name="us-west-2")

    def test_service_and_backup_fail_independently_and_redact_diagnostics(self):
        self.verify.side_effect = ops.hub_recovery.Hold("token-secret")
        self.service["runningCount"] = 0
        self.reply.status = 301
        report = ops.check("hub", NOW)
        self.assertEqual(set(report["alerts"]), {"service", "readiness", "hubBackup"})
        self.assertNotIn("token-secret", json.dumps(report))
        self.assertEqual(self.https.call_count, 1)
        self.reply.status = 200
        self.reply.read.return_value = b'{"ok":true,"migrations":"current","relay":"ok","instances":"ok","maintenance":"read_only"}'
        self.assertIn("readiness", ops.check("hub", NOW)["alerts"])

    def test_watch_rechecks_and_check_exits_nonzero_without_credentials(self):
        with (
            patch.object(pilot, "session", side_effect=PermissionError("token-secret")),
            patch.object(ops.sys, "stdout", io.StringIO()) as out,
        ):
            self.assertEqual(ops.main(["hub"]), 1)
            self.assertIn("inventory", json.loads(out.getvalue())["alerts"])
            self.assertNotIn("token-secret", out.getvalue())
            with (
                patch.object(ops.time, "sleep", side_effect=[None, KeyboardInterrupt]),
                self.assertRaises(KeyboardInterrupt),
            ):
                ops.main(["hub", "--watch"])
            self.assertEqual(len(out.getvalue().splitlines()), 3)


class TrialTests(unittest.TestCase):
    def setUp(self):
        self.folder = Path(self.enterContext(TemporaryDirectory())).resolve()
        self.start = int(NOW.timestamp()) - 61 * 60
        self.state = dict(
            name=NAME,
            started=self.start,
            project=str(uuid4()),
            stack=f"arn:aws:cloudformation:{REGION}:{ACCOUNT}:stack/{NAME}/{uuid4()}",
        )
        self.write("state", self.state)
        cf = Mock()
        cf.describe_stacks.return_value = {
            "Stacks": [
                dict(
                    StackId=self.state["stack"],
                    StackName=NAME,
                    StackStatus="CREATE_COMPLETE",
                    Tags=[
                        dict(Key=k, Value=v)
                        for k, v in dict(
                            Name=NAME, Purpose=PURPOSE, Mode="self-service-v1"
                        ).items()
                    ],
                )
            ]
        }
        self.s3 = Mock()
        self.s3.meta.region_name = REGION
        self.s3.get_bucket_versioning.return_value = {"Status": "Enabled"}
        self.s3.get_public_access_block.return_value = {
            "PublicAccessBlockConfiguration": dict(
                BlockPublicAcls=True,
                IgnorePublicAcls=True,
                BlockPublicPolicy=True,
                RestrictPublicBuckets=True,
            )
        }
        self.s3.head_object.return_value = dict(
            VersionId="pin", ContentLength=300, ServerSideEncryption="AES256"
        )
        services = dict(cloudformation=cf, s3=self.s3)
        self.enterContext(
            patch.object(pilot, "session", return_value=services.__getitem__)
        )
        self.pin = dict(
            name=NAME,
            captured=self.start + 60 * 60,
            key="beta/" + "a" * 32 + ".zip",
            version="pin",
            sha256="0" * 64,
            size=300,
            objects=1,
        )

    def write(self, name, record):
        path = self.folder / name
        path.write_text(json.dumps(record))
        path.chmod(0o600)

    def alerts(self, now=NOW):
        return ops.check("trial", now, self.folder, 30)["alerts"]

    def test_existing_beta_window_checks_local_deadlines_even_without_cloud_access(
        self,
    ):
        grant = dict(
            id="w", workspace="ws", expiresAt=(NOW + timedelta(minutes=5)).isoformat()
        )
        self.write("grant.json", grant)

        def alerts(at):
            return ops.check("hub", at, self.folder)["alerts"]

        with patch.object(pilot, "session", side_effect=PermissionError("private")):
            self.assertEqual(set(alerts(NOW)), {"inventory"})
            self.assertIn("cleanup", alerts(NOW + timedelta(minutes=5)))
            self.write(
                "receipts.json",
                dict(
                    grant="w",
                    workspace="ws",
                    receipts=[dict(state="ready", retireAt=NOW.isoformat())],
                ),
            )
            self.assertIn("cleanup", alerts(NOW))
            self.write(
                "drained", dict(state="drained", outstandingServers=0, unconfirmed=0)
            )
            self.assertIn("cleanup", alerts(NOW))
            self.write(
                "receipts.json", dict(grant="other", workspace="ws", receipts=[])
            )
            self.assertIn("cleanup", alerts(NOW))
            self.write(
                "receipts.json",
                dict(grant="w", workspace="ws", receipts=[dict(state="removed")]),
            )
            self.assertNotIn("cleanup", alerts(NOW + timedelta(minutes=5)))

    def test_missed_backup_and_confirmed_drain_are_independent(self):
        self.assertIn("backupDue", self.alerts())
        self.write(
            "grant.json",
            dict(id="original", expiresAt=(NOW + timedelta(minutes=5)).isoformat()),
        )
        self.write("provider-pending", {})
        self.write(
            "receipts.json",
            dict(
                grant="original",
                receipts=[dict(state="ready", retireAt=NOW.isoformat())],
            ),
        )
        self.assertIn("cleanup", self.alerts())
        self.assertIn("teardown", self.alerts(NOW + timedelta(hours=1)))
        self.write(
            "drained", dict(state="drained", outstandingServers=0, unconfirmed=0)
        )
        self.assertIn("cleanup", self.alerts())
        (self.folder / "provider-pending").unlink()
        self.assertNotIn("cleanup", self.alerts())

    def test_only_private_current_vault_pin_and_matching_drill_clear_alerts(self):
        self.write("backup.json", self.pin)
        self.write(
            "recovery.json",
            dict(sha256="1" * 64, finished=int(NOW.timestamp()), tables=34, objects=1),
        )
        self.assertIn("restoreDue", self.alerts())
        self.write(
            "recovery.json",
            dict(
                sha256=self.pin["sha256"],
                finished=int(NOW.timestamp()),
                tables=34,
                objects=1,
            ),
        )
        self.assertFalse(self.alerts())
        self.s3.head_object.assert_called_with(
            Bucket=NAME + "-vault",
            ExpectedBucketOwner=ACCOUNT,
            Key=self.pin["key"],
            VersionId="pin",
        )
        self.assertIn("backupDue", self.alerts(NOW + timedelta(minutes=29)))
        self.s3.head_object.return_value["VersionId"] = "wrong"
        self.assertIn("vault", self.alerts())
        (self.folder / "backup.json").chmod(0o644)
        self.assertIn("vault", self.alerts())

    def test_vault_failure_cannot_hide_grant_expiry_or_trigger_mutations(self):
        self.write("backup.json", self.pin)
        self.write("grant.json", dict(id="g", expiresAt=NOW.isoformat()))
        self.write("provider-pending", {})
        self.s3.head_object.side_effect = PermissionError("private payload")
        report = self.alerts()
        self.assertEqual(set(report), {"vault", "cleanup"})
        self.assertNotIn("private payload", json.dumps(report))
        self.assertTrue((self.folder / "provider-pending").exists())
        self.s3.delete_objects.assert_not_called()
