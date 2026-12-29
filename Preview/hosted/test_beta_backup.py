"""Fake S3 with optional isolated PostgreSQL 17 round trip (B4_BETA_PG_BIN)."""

from hashlib import sha256
import io
import json
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import beta_backup as backup
import pilot
import stack

ROOT = Path(__file__).resolve().parents[2]
BIN = os.environ.get("B4_BETA_PG_BIN")
NAME = "b4-preview-012345abcdef"
ORG, OWNER, PROJECT, DEVICE = [f"00000000-0000-4000-8000-{n:012d}" for n in range(4)]
BODY = b"revision content\n"
DIGEST = sha256(BODY).hexdigest()
TREE = sha256(
    f"b4-project-tree-v1\nsrc/index.ts\t{DIGEST}\t{len(BODY)}\t0\n".encode()
).hexdigest()
KEY = "/".join((ORG, OWNER, PROJECT, DIGEST))
LOCAL = dict(
    PGHOST="127.0.0.1", PGUSER="postgres", PGPORT="54510", PGDATABASE="postgres"
)


class FakeS3:
    meta = SimpleNamespace(region_name=stack.REGION)
    versioned = True
    private = True

    def __init__(self):
        self.data = {KEY: BODY}
        self.archives = {}

    def get_bucket_versioning(self, **args):
        assert args["Bucket"] in (NAME + "-data", NAME + "-vault")
        assert args["ExpectedBucketOwner"] == stack.ACCOUNT
        return dict(Status="Enabled" if self.versioned else "Suspended")

    def get_public_access_block(self, **args):
        self.get_bucket_versioning(**args)
        return dict(
            PublicAccessBlockConfiguration=dict(
                BlockPublicAcls=self.private,
                BlockPublicPolicy=True,
                IgnorePublicAcls=True,
                RestrictPublicBuckets=True,
            )
        )

    def put_object(self, **args):
        assert args["Bucket"] == NAME + "-vault"
        assert args["ExpectedBucketOwner"] == stack.ACCOUNT
        assert args["ServerSideEncryption"] == "AES256" and args["IfNoneMatch"] == "*"
        key = args["Key"]
        assert key not in self.archives
        self.archives[key] = args["Body"]
        return dict(VersionId="pinned")

    def get_object(self, **args):
        self.get_bucket_versioning(**args)
        if args["Bucket"] == NAME + "-data":
            body = self.data[args["Key"]]
        else:
            assert args["VersionId"] == "pinned"
            body = self.archives[args["Key"]]
        return dict(VersionId="pinned", Body=io.BytesIO(body), ContentLength=len(body))


class GuardTests(unittest.TestCase):
    def test_scope_and_public_access(self):
        s3 = FakeS3()
        for name in ("prod", NAME + "-data", NAME + "/.."):
            with self.assertRaises(ValueError):
                backup._bucket(s3, name, "data")
        for attribute in ("versioned", "private"):
            s3 = FakeS3()
            setattr(s3, attribute, False)
            with self.assertRaises(ValueError):
                backup._bucket(s3, NAME, "vault")

    def test_tunnel_and_restore_scope(self):
        source = dict(
            LOCAL,
            PGHOST=NAME + ".db.us-east-2.rds.amazonaws.com",
            PGHOSTADDR="127.0.0.1",
            PGDATABASE="b4preview",
            PGPASSWORD="private",
            PGSSLMODE="verify-full",
            PGSSLROOTCERT="/local/ca.pem",
        )
        backup._environment(source)
        for change in (
            dict(PGSSLMODE="require"),
            dict(PGHOSTADDR="192.0.2.4"),
            dict(PGDATABASE="prod"),
            dict(PGSERVICE="external"),
        ):
            with self.assertRaises(ValueError):
                backup._environment(source | change)
        for env in (
            source,
            LOCAL | dict(PGPASSWORD="private"),
            LOCAL | dict(PGHOST="localhost"),
        ):
            with self.assertRaises(ValueError):
                backup._environment(env, local_restore=True)

    def test_corrupt_source_is_refused(self):
        s3 = FakeS3()
        s3.data[KEY] = b"!" * len(BODY)
        with self.assertRaisesRegex(ValueError, "verification"):
            backup._read(s3, backup._bucket(s3, NAME, "data"), KEY, len(BODY), DIGEST)


@unittest.skipUnless(
    BIN, "Set B4_BETA_PG_BIN to the PostgreSQL 17 client bin directory"
)
class IndependentRestoreTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        source, _ = cls.enterClassContext(backup._cluster())
        cls.target, _ = cls.enterClassContext(backup._cluster())
        cls.source = dict(source, PGDATABASE="b4preview", PGUSER="beta_admin")
        backup._sql(
            BIN,
            source,
            """
            CREATE ROLE beta_admin LOGIN NOSUPERUSER NOBYPASSRLS;
            CREATE ROLE b4hub_app NOLOGIN;
            CREATE DATABASE b4preview OWNER beta_admin;
        """,
        )
        schemas = sorted((ROOT / "Hub/crates/b4hub-db/migrations").glob("*.sql"))
        for path in schemas + [ROOT / "Preview/hub/schema.sql"]:
            backup._sql(BIN, cls.source, path.read_text())
        files = json.dumps(
            [dict(path="src/index.ts", size=len(BODY), sha256=DIGEST, executable=False)]
        )
        backup._sql(
            BIN,
            cls.source,
            f"""
            SET b4hub.org_id='{ORG}';
            INSERT INTO orgs(id,slug,name) VALUES('{ORG}', 'beta', 'Beta');
            INSERT INTO users(id,org_id,username,display_name) VALUES('{OWNER}', '{ORG}', 'test', 'Reader');
            INSERT INTO devices(id,org_id,user_id,name,platform)
              VALUES('{DEVICE}', '{ORG}', '{OWNER}', 'Local', 'macos');
            INSERT INTO b4projects.projects (org_id,owner_id,project_id,writer_id,writer_revision,
                writer_token,generation,tree_sha256,paused,preview,preview_state)
              VALUES('{ORG}', '{OWNER}', '{PROJECT}', '{DEVICE}', gen_random_uuid(),
                gen_random_uuid(), 2, '{TREE}', false, false, 'disabled');
            INSERT INTO b4projects.revisions
              SELECT '{ORG}', '{OWNER}', '{PROJECT}', n, gen_random_uuid(), '{TREE}', '{files}', now()
              FROM generate_series(1,2) AS n;
        """,
        )

    def test_recover_from_vault_with_rls_and_without_source_or_roles(self):
        s3 = FakeS3()
        receipt = backup.backup(s3, NAME, self.source, bin_dir=BIN)
        self.assertEqual(receipt["objects"], 1)
        s3.data.clear()
        destination = Path(self.enterContext(TemporaryDirectory())).resolve() / "source"

        def restore(pin):
            return backup.restore(
                s3, NAME, pin, self.target, bin_dir=BIN, directory=destination
            )

        with self.assertRaises(ValueError):
            restore(dict(receipt, sha256="0" * 64))
        self.assertFalse(destination.exists())
        result = restore(receipt)
        local = dict(self.target, PGDATABASE=result["database"])
        self.assertEqual(
            backup._sql(BIN, local, "SELECT count(*) FROM b4projects.revisions;"), "2"
        )
        self.assertEqual(
            backup._sql(BIN, local, "SELECT count(*) FROM public.users;"), "1"
        )
        self.assertEqual(
            backup._sql(
                BIN, local, "SELECT count(*) FROM pg_roles WHERE rolname='b4hub_app';"
            ),
            "0",
        )
        self.assertEqual((destination / KEY).read_bytes(), BODY)
        with self.assertRaises(ValueError):
            restore(receipt)

    def test_operator_uses_only_pinned_vault_and_removes_its_cluster(self):
        s3 = FakeS3()
        receipt = backup.backup(s3, NAME, self.source, bin_dir=BIN)
        s3.data.clear()
        folder = Path(self.enterContext(TemporaryDirectory())).resolve()
        arn = f"arn:aws:cloudformation:{stack.REGION}:{stack.ACCOUNT}:stack/{NAME}/{OWNER}"
        state = dict(stack=arn, name=NAME, project=PROJECT)
        for key, payload in (("state", state), ("backup.json", receipt)):
            path = folder / key
            path.write_text(json.dumps(payload))
            path.chmod(0o600)
        tags = dict(Name=NAME, Purpose=stack.PURPOSE, Mode="self-service-v1")

        def describe(StackName):
            self.assertEqual(StackName, arn)
            return {
                "Stacks": [
                    dict(
                        StackId=arn,
                        StackName=NAME,
                        StackStatus="CREATE_COMPLETE",
                        Tags=[dict(Key=k, Value=v) for k, v in tags.items()],
                    )
                ]
            }

        services = dict(s3=s3, cloudformation=SimpleNamespace(describe_stacks=describe))
        self.enterContext(
            patch.object(pilot, "session", return_value=services.__getitem__)
        )
        capture = self.enterContext(
            patch.object(backup, "restore", wraps=backup.restore)
        )
        self.assertEqual(backup.verify(folder)["objects"], 1)
        location = capture.call_args.kwargs["directory"].parent
        self.assertFalse(location.exists())

        # A failed pin still stops and cleans the independent cluster.
        (folder / "backup.json").write_text(json.dumps(dict(receipt, sha256="0" * 64)))
        with self.assertRaises(ValueError):
            backup.verify(folder)
        self.assertFalse(capture.call_args.kwargs["directory"].parent.exists())
        tags["Mode"] = "other"
        with self.assertRaisesRegex(ValueError, "self-service"):
            backup.verify(folder)
        self.assertEqual(capture.call_count, 2)

    def test_invalid_revision_never_yields_a_backup(self):
        s3 = FakeS3()

        def replace_tree(value):
            backup._sql(
                BIN,
                self.source,
                f"""
                SET b4hub.org_id='{ORG}';
                UPDATE b4projects.revisions SET tree_sha256='{value}' WHERE generation=1;
            """,
            )

        replace_tree(DIGEST)
        try:
            with self.assertRaisesRegex(ValueError, "manifest"):
                backup.backup(s3, NAME, self.source, bin_dir=BIN)
        finally:
            replace_tree(TREE)
        self.assertFalse(s3.archives)

    def test_more_than_one_org_never_yields_a_partial_backup(self):
        s3 = FakeS3()
        backup._sql(
            BIN,
            self.source,
            "INSERT INTO orgs(id,slug,name) VALUES(gen_random_uuid(),'other','Other');",
        )
        try:
            with self.assertRaises(ValueError):
                backup.backup(s3, NAME, self.source, bin_dir=BIN)
        finally:
            backup._sql(BIN, self.source, "DELETE FROM orgs WHERE slug='other';")
        self.assertFalse(s3.archives)
