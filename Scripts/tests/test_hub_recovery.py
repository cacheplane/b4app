"""The release check must prove the scheduled point and its own copy."""

import sys
import unittest
from copy import deepcopy
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Infra" / "scripts"))
import hub_recovery as gate


class RecoveryTests(unittest.TestCase):
    def setUp(self):
        self.day = datetime(2026, 12, 20, 6, tzinfo=timezone.utc)
        self.job = dict(
            CreationDate=self.day,
            State="COMPLETED",
            ResourceArn="db",
            BackupVaultName="source",
            CreatedBy=dict(BackupPlanId="plan", BackupRuleId="rule"),
            RecoveryPointArn="point",
            BackupJobId="job",
        )

    def scheduled(self, *jobs):
        return gate.scheduled(jobs, "db", "source", "plan", "rule", self.day)

    def test_on_demand_and_prior_runs_do_not_qualify(self):
        for changes in [
            dict(CreatedBy={}),
            dict(CreationDate=self.day - timedelta(days=1)),
            dict(CreatedBy=dict(BackupPlanId="plan", BackupRuleId="other")),
            dict(State="FAILED"),
            dict(ResourceArn="other"),
            dict(BackupVaultName="other"),
        ]:
            with self.subTest(changes=changes), self.assertRaises(gate.Hold):
                self.scheduled(dict(self.job, **changes))
        self.assertIs(self.scheduled(dict(self.job, CreatedBy={}), self.job), self.job)

    def test_match_copy_to_exact_source(self):
        copy = dict(
            State="COMPLETED",
            SourceRecoveryPointArn="point",
            CreatedByBackupJobId="job",
            DestinationBackupVaultArn="west",
            DestinationRecoveryPointArn="copy",
        )
        self.assertEqual(gate.copied([copy], self.job, "west"), "copy")
        for field in copy.keys() - {"DestinationRecoveryPointArn"}:
            with self.subTest(field=field), self.assertRaises(gate.Hold):
                gate.copied([dict(copy, **{field: "different"})], self.job, "west")

    def test_available_encrypted_snapshot_required(self):
        point = dict(
            ResourceArn="db",
            Status="COMPLETED",
            IsEncrypted=True,
            EncryptionKeyArn="key",
            RecoveryPointArn="point",
            BackupVaultArn="vault",
            Lifecycle=dict(DeleteAfterDays=35),
        )
        snap = dict(
            DBSnapshotArn="point",
            DbiResourceId="original",
            DBInstanceIdentifier="source",
            Encrypted=True,
            Status="available",
            KmsKeyId="key",
        )
        vault = dict(BackupVaultArn="vault", EncryptionKeyArn="key")
        gate.check_point(point, snap, vault, "source", "db", "point", "original")
        for obj, field in [
            (snap, "Status"),
            (point, "ResourceArn"),
            (point, "IsEncrypted"),
            (point, "Lifecycle"),
            (snap, "KmsKeyId"),
            (snap, "DBSnapshotArn"),
            (snap, "DbiResourceId"),
        ]:
            with self.subTest(field=field), self.assertRaises(gate.Hold):
                a, b = deepcopy(point), deepcopy(snap)
                (a if obj is point else b)[field] = False
                gate.check_point(a, b, vault, "source", "db", "point", "original")

    def test_recovery_requires_a_fresh_nonempty_window(self):
        now = self.day + timedelta(hours=2)
        gate.check_window(self.day, now - timedelta(minutes=4), now)
        for start, end in [
            (None, None),
            (self.day, self.day),
            (self.day, now - timedelta(hours=1)),
            (self.day, now + timedelta(hours=1)),
        ]:
            with self.subTest(start=start, end=end), self.assertRaises(gate.Hold):
                gate.check_window(start, end, now)
