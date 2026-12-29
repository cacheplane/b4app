"""Offline checks for the disposable host. No AWS SDK, key generation or SSH."""

import json
import sys
import time
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import Mock, call, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pilot
import stack

NAME = "b4-preview-012345abcdef"
PUBLIC = "ssh-ed25519 " + "A" * 68
ACCOUNT = "355069727528"
PROJECT = "12101210-1210-4210-8210-121012101210"
ARN = f"arn:aws:cloudformation:us-east-2:{ACCOUNT}:stack/{NAME}/{PROJECT}"
BUCKETS = {s.title(): f"{NAME}-{s}" for s in ("data", "vault", "stage")}


class GuardTests(unittest.TestCase):
    def test_profile_region_and_caller_are_mandatory(self):
        sdk = Mock()
        sts = sdk.Session.return_value.client.return_value
        with (
            patch.dict(sys.modules, {"boto3": sdk, "botocore.config": Mock()}),
            patch.object(
                pilot, "os", SimpleNamespace(environ={"AWS_PROFILE": "other"})
            ),
        ):
            with self.assertRaises(ValueError):
                pilot.session()
            sdk.Session.assert_not_called()
            pilot.os.environ.clear()
            sts.get_caller_identity.return_value = {"Account": "000000000000"}
            with self.assertRaises(ValueError):
                pilot.session()
            sts.get_caller_identity.return_value = {"Account": ACCOUNT}
            pilot.session()
            sdk.Session.assert_called_with(
                profile_name="b4hub-test", region_name="us-east-2"
            )
            self.assertEqual(sts.get_caller_identity.call_count, 2)

    def test_only_fresh_names_and_public_key_material(self):
        for name in ("production", NAME.upper(), NAME[:-1], NAME + "-data"):
            with self.subTest(name=name), self.assertRaises(ValueError):
                stack.template(name, PUBLIC)
        with self.assertRaises(ValueError):
            stack.template(NAME, PUBLIC + "\nextra")

    def test_no_ingress_and_only_private_versioned_buckets(self):
        items = stack.template(NAME, PUBLIC)["Resources"]
        self.assertFalse(items["Firewall"]["Properties"].get("SecurityGroupIngress"))
        host = items["Host"]["Properties"]
        self.assertEqual(host["MetadataOptions"]["HttpTokens"], "required")
        self.assertEqual(host["InstanceInitiatedShutdownBehavior"], "terminate")
        for logical, bucket in BUCKETS.items():
            props = items[logical]["Properties"]
            self.assertEqual(props["BucketName"], bucket)
            self.assertEqual(props["VersioningConfiguration"]["Status"], "Enabled")
            block = props["PublicAccessBlockConfiguration"]
            self.assertEqual(len(block), 4)
            self.assertTrue(all(block.values()))


class PilotTests(unittest.TestCase):
    def setUp(self):
        self.folder = Path(self.enterContext(TemporaryDirectory())).resolve()
        self.state = dict(
            stack=ARN, name=NAME, project=PROJECT, started=int(time.time())
        )
        (self.folder / "state").write_text(json.dumps(self.state))
        self.keys = ["id", "id.pub", "hosts", "fixture.json"]
        for name in self.keys:
            (self.folder / name).touch()
        self.cf, self.s3 = Mock(), Mock()
        services = {"cloudformation": self.cf, "s3": self.s3}
        self.enterContext(
            patch.object(pilot, "session", return_value=services.__getitem__)
        )
        self.enterContext(patch.object(pilot.os, "umask"))
        self.process = self.enterContext(patch.object(pilot, "subprocess"))
        self.desc = dict(
            StackId=ARN,
            StackName=NAME,
            StackStatus="CREATE_COMPLETE",
            Tags=[
                dict(Key="Purpose", Value=stack.PURPOSE),
                dict(Key="Name", Value=NAME),
            ],
            Outputs=[dict(OutputKey="Instance", OutputValue="i-" + "a" * 17)],
        )
        self.cf.describe_stacks.return_value = {"Stacks": [self.desc]}
        self.resources = [
            dict(
                LogicalResourceId=logical,
                PhysicalResourceId=bucket,
                ResourceType="AWS::S3::Bucket",
                ResourceStatus="CREATE_COMPLETE",
            )
            for logical, bucket in BUCKETS.items()
        ]
        self.cf.list_stack_resources.return_value = {
            "StackResourceSummaries": self.resources
        }
        self.s3.get_bucket_tagging.return_value = {
            "TagSet": [dict(Key="aws:cloudformation:stack-id", Value=ARN)]
        }
        self.s3.list_object_versions.return_value = {}

    def action(self, action="destroy"):
        pilot.run(SimpleNamespace(directory=self.folder, action=action))

    def test_rejects_reused_or_shared_directories(self):
        with self.assertRaises(ValueError):
            self.action("up")
        self.folder.chmod(0o755)
        with self.assertRaises(ValueError):
            self.action()
        self.process.run.assert_not_called()
        self.assertFalse(self.cf.mock_calls)

    def test_rejects_invalid_state_before_describing_any_stack(self):
        for changes in [
            dict(name="production"),
            dict(stack=ARN.replace(ACCOUNT, "000000000000")),
            dict(stack=ARN.replace("us-east-2", "us-west-2")),
            dict(stack=ARN.replace(NAME, NAME[:-1] + "0")),
            dict(project=PROJECT + " extra"),
        ]:
            (self.folder / "state").write_text(json.dumps(dict(self.state, **changes)))
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                self.action()
        self.cf.describe_stacks.assert_not_called()

    def test_stack_identity_and_both_tags_must_match(self):
        for changes in [
            dict(StackId=ARN + "0"),
            dict(StackName="other"),
            dict(Tags=self.desc["Tags"][:1]),
            dict(Tags=self.desc["Tags"][1:]),
        ]:
            self.cf.describe_stacks.return_value = {
                "Stacks": [dict(self.desc, **changes)]
            }
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                self.action()
        self.cf.list_stack_resources.assert_not_called()
        self.cf.delete_stack.assert_not_called()

    def test_provider_interruption_preserves_ledger_until_cleanup(self):
        self.process.run.side_effect = TimeoutError
        with patch.object(sys, "stdin", SimpleNamespace(isatty=lambda: False)):
            with self.assertRaises(TimeoutError):
                self.action("provider")
            with self.assertRaises(ValueError):
                self.action()
            self.cf.delete_stack.assert_not_called()
            self.process.run.side_effect = None
            self.action("cleanup")
        self.assertFalse((self.folder / "provider-pending").exists())

    def test_bucket_names_and_stack_tags_must_match(self):
        self.resources[-1]["PhysicalResourceId"] = "other"
        with self.assertRaises(ValueError):
            self.action()
        self.s3.get_bucket_tagging.assert_not_called()
        self.resources[-1]["PhysicalResourceId"] = BUCKETS["Stage"]
        good = self.s3.get_bucket_tagging.return_value
        other = {"TagSet": [dict(Key="aws:cloudformation:stack-id", Value="other")]}
        self.s3.get_bucket_tagging.side_effect = [good, good, other]
        with self.assertRaises(ValueError):
            self.action()
        self.s3.list_object_versions.assert_not_called()
        self.cf.delete_stack.assert_not_called()

    def test_partial_s3_error_preserves_stack_and_local_keys(self):
        self.s3.list_object_versions.side_effect = [
            {"Versions": [dict(Key="file", VersionId="1")]},
            {},
            {},
            {},
        ]
        self.s3.delete_objects.return_value = {"Errors": [{"Code": "AccessDenied"}]}
        with self.assertRaises(ValueError):
            self.action()
        self.cf.delete_stack.assert_not_called()
        self.assertTrue(all((self.folder / name).exists() for name in self.keys))

    def test_retry_finishes_interrupted_delete_without_repeating_writes(self):
        self.desc["StackStatus"] = "DELETE_IN_PROGRESS"
        with self.assertRaises(ValueError):
            self.action()
        self.assertTrue(all((self.folder / name).exists() for name in self.keys))
        self.desc["StackStatus"] = "DELETE_COMPLETE"
        with patch("builtins.print"):
            self.action()
        self.assertFalse(self.s3.mock_calls)
        self.cf.delete_stack.assert_not_called()
        self.assertEqual({p.name for p in self.folder.iterdir()}, {"state"})

    def test_remove_versions_and_delete_markers_then_confirm_before_unlinking(self):
        version = dict(Key="file", VersionId="1")
        marker = dict(Key="file", VersionId="2")
        self.s3.list_object_versions.side_effect = [
            {"Versions": [version], "DeleteMarkers": [marker]},
            {},
            {},
            {},
        ]
        self.s3.delete_objects.return_value = {}

        def finish(**kwargs):
            self.assertEqual(kwargs["StackName"], ARN)
            self.assertTrue(all((self.folder / name).exists() for name in self.keys))
            self.desc["StackStatus"] = "DELETE_COMPLETE"

        self.cf.get_waiter.return_value.wait.side_effect = finish
        with patch("builtins.print"):
            self.action()
        targets = [
            dict(Bucket=b, ExpectedBucketOwner=ACCOUNT) for b in BUCKETS.values()
        ]
        self.assertEqual(
            self.s3.get_bucket_tagging.call_args_list, [call(**t) for t in targets]
        )
        self.s3.delete_objects.assert_called_once_with(
            **targets[0], Delete=dict(Objects=[version, marker], Quiet=True)
        )
        self.cf.delete_stack.assert_called_once_with(StackName=ARN)
        self.assertEqual({p.name for p in self.folder.iterdir()}, {"state"})


if __name__ == "__main__":
    unittest.main()
