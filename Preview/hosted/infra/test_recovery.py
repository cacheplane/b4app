"""Object-only recovery for the existing beta. Never create a real service client."""

from dataclasses import replace
from fnmatch import fnmatchcase
from io import BytesIO
from pathlib import Path
import sys
import unittest
from unittest.mock import patch
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from infra import recovery as drill
from infra import storage


class RecoveryTests(unittest.TestCase):
    def setUp(self):
        self.revisions, self.data, self.vault = self.inputs = drill.fixture()
        self.key, self.version = next(iter(self.data.versions))

    def test_full_rehearsal_counts_history_and_markers_in_both_buckets(self):
        self.assertEqual(
            drill.rehearse(),
            dict(
                mode="offline-simulation",
                revisions=2,
                restoredObjects=5,
                removedVersions=12,
                removedMarkers=6,
                remainingVersions=0,
            ),
        )

    def test_keys_and_write_conditions_match_the_unattached_policies(self):
        pin = drill.backup(*self.inputs)
        resources = storage.template(drill.NAME)["Resources"]
        for name in ("BackupPolicy", "RestorePolicy"):
            statements = resources[name]["Properties"]["PolicyDocument"]["Statement"]
            reads = [r for r in statements if r["Action"] == "s3:GetObjectVersion"]
            vault = f"arn:aws:s3:::{drill.NAME}-vault/{pin.key}"
            data = f"arn:aws:s3:::{drill.NAME}-data/{self.key}"
            self.assertTrue(any(fnmatchcase(vault, r["Resource"]) for r in reads))
            if name == "BackupPolicy":
                (get,) = [r for r in statements if r["Action"] == "s3:GetObject"]
                (put,) = [r for r in statements if r["Action"] == "s3:PutObject"]
                self.assertTrue(fnmatchcase(data, get["Resource"]))
                self.assertTrue(fnmatchcase(vault, put["Resource"]))
                self.assertEqual(
                    put["Condition"]["StringEquals"],
                    {
                        "s3:x-amz-server-side-encryption": "AES256",
                        "s3:if-none-match": "*",
                    },
                )
            self.assertFalse(
                any("Delete" in str(r) or "List" in str(r) for r in statements)
            )

    def test_wrong_scope_or_unsafe_bucket_blocks_backup(self):
        for logical in ("Data", "Vault"):
            for field, value in (
                ("owner", "000000000000"),
                ("region", "us-west-2"),
                ("BucketName", "b4hub-test"),
                ("VersioningConfiguration", {"Status": "Suspended"}),
                ("PublicAccessBlockConfiguration", {"IgnorePublicAcls": True}),
            ):
                with self.subTest(logical=logical, field=field):
                    revisions, data, vault = drill.fixture()
                    bucket = data if logical == "Data" else vault
                    if hasattr(bucket, field):
                        setattr(bucket, field, value)
                    else:
                        bucket.props[field] = value
                    with self.assertRaisesRegex(ValueError, "bucket scope"):
                        drill.backup(revisions, data, vault)
                    self.assertFalse(vault.versions)

    def test_inventory_must_match_both_pinned_trees(self):
        for files in ([], [("src/file", "f" * 64, 1)], [("src/file", "../x", 1)]):
            with self.assertRaises(ValueError):
                drill.backup({**self.revisions, 1: files}, self.data, self.vault)
        del self.revisions[2]
        with self.assertRaisesRegex(ValueError, "history"):
            drill.backup(*self.inputs)
        self.assertFalse(self.vault.versions)

    def test_missing_changed_unversioned_or_deleted_source_never_reaches_vault(self):
        body = self.data.versions.pop((self.key, self.version))
        with self.assertRaisesRegex(ValueError, "Missing source"):
            drill.backup(*self.inputs)
        for version, content in (
            ("null", body),
            ("v2", b"!" * len(body)),
            ("v3", None),
        ):
            self.data.versions[self.key, version] = content
            with self.assertRaises(ValueError):
                drill.backup(*self.inputs)
            self.assertFalse(self.vault.versions)

    def test_no_overwrite_and_no_fallback_to_current_object(self):
        pin = drill.backup(*self.inputs)
        with self.assertRaisesRegex(ValueError, "already exists"):
            drill.backup(*self.inputs)
        self.data.versions.clear()
        self.vault.versions[pin.key, "later"] = b"untrusted replacement"
        self.assertEqual(drill.restore(self.revisions, self.vault, pin), 5)
        for change in (
            dict(key="beta/other.zip"),
            dict(version="later"),
            dict(version="null"),
            dict(version="missing"),
            dict(size=pin.size - 1),
            dict(sha="f" * 64),
        ):
            with self.assertRaises(ValueError):
                drill.restore(self.revisions, self.vault, replace(pin, **change))

    def test_even_repinned_archive_cannot_add_paths_or_modify_objects(self):
        pin = drill.backup(*self.inputs)
        pair = pin.key, pin.version
        with ZipFile(BytesIO(self.vault.versions[pair])) as archive:
            entries = {key: archive.read(key) for key in archive.namelist()}
        for change in (
            {"../outside": b""},
            {"database.dump": b""},
            {"manifest.json": b"!" * len(entries["manifest.json"])},
            {self.key: b"!" * len(entries[self.key])},
        ):
            buffer = BytesIO()
            with ZipFile(buffer, "w") as archive:
                for key, body in (entries | change).items():
                    archive.writestr(key, body)
            altered = self.vault.versions[pair] = buffer.getvalue()
            bad = replace(pin, sha=drill.digest(altered), size=len(altered))
            with self.assertRaises(ValueError):
                drill.restore(self.revisions, self.vault, bad)

    def test_cleanup_stops_before_any_deletion_on_drift_or_unreviewed_inventory(self):
        pin = drill.backup(*self.inputs)
        reviewed = drill.cleanup_plan(*self.inputs, pin)
        for bucket, key, version in (
            (self.data, self.key, "new"),
            (self.vault, pin.key, "new"),
            (self.data, self.key, "null"),
            (self.data, "another/" + self.key, "other"),
            (self.vault, "beta/other.zip", "other"),
        ):
            bucket.versions[key, version] = None
            before = self.data.versions.copy(), self.vault.versions.copy()
            with self.assertRaises(ValueError):
                drill.erase_simulation(*self.inputs, pin, reviewed)
            self.assertEqual((self.data.versions, self.vault.versions), before)
            del bucket.versions[key, version]
        self.vault.uploads.add((pin.key, "unfinished"))
        with self.assertRaisesRegex(ValueError, "incomplete uploads"):
            drill.cleanup_plan(*self.inputs, pin)

    def test_restore_readback_failure_preserves_buckets_and_removes_staging(self):
        pin = drill.backup(*self.inputs)
        reviewed = drill.cleanup_plan(*self.inputs, pin)
        staged = []

        def damaged(path):
            staged.append(path)
            return b"corrupt"

        with (
            patch.object(Path, "read_bytes", damaged),
            self.assertRaisesRegex(ValueError, "verification"),
        ):
            drill.erase_simulation(*self.inputs, pin, reviewed)
        self.assertFalse(staged[0].parent.exists())
        self.assertEqual(drill.cleanup_plan(*self.inputs, pin), reviewed)
