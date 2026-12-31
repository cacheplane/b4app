"""Inspect the disabled beta integration template entirely offline."""

import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from infra import storage
from stack import ACCOUNT, REGION

NAME = "b4-preview-abcdef123456"


class StorageTests(unittest.TestCase):
    def setUp(self):
        self.body = storage.template(NAME)
        self.resources = self.body["Resources"]

    def props(self, logical):
        return self.resources[logical]["Properties"]

    def test_every_resource_and_output_requires_test_account_region_and_opt_in(self):
        for name in (
            "b4hub-prod",
            "b4-preview-test",
            NAME + "-data",
            "b4-preview-12345678901*",
        ):
            with self.assertRaises(ValueError):
                storage.template(name)
        self.assertEqual(
            self.body["Parameters"]["EnableStorage"]["Default"], "disabled"
        )
        self.assertEqual(
            self.body["Conditions"]["Enabled"],
            {
                "Fn::And": [
                    {"Fn::Equals": [{"Ref": "EnableStorage"}, "enabled"]},
                    {"Fn::Equals": [{"Ref": "AWS::AccountId"}, ACCOUNT]},
                    {"Fn::Equals": [{"Ref": "AWS::Region"}, REGION]},
                ]
            },
        )
        for item in [*self.resources.values(), *self.body["Outputs"].values()]:
            self.assertEqual(item["Condition"], "Enabled")
        self.assertEqual(
            set(self.body["Outputs"]),
            {
                "DataBucketName",
                "VaultBucketName",
                "WebTaskRoleArn",
                "WorkerRoleArn",
                "WorkerInstanceProfile",
                "BackupPolicyArn",
                "RestorePolicyArn",
            },
        )
        self.assertEqual(
            {r["Type"] for r in self.resources.values()},
            {
                "AWS::S3::Bucket",
                "AWS::S3::BucketPolicy",
                "AWS::IAM::Role",
                "AWS::IAM::InstanceProfile",
                "AWS::IAM::ManagedPolicy",
            },
        )
        self.assertNotIn("prod", json.dumps(self.body))

    def test_separate_versioned_retained_buckets_with_tls_and_explicit_vault_denial(
        self,
    ):
        for key in ("Data", "Vault"):
            bucket = self.props(key)
            self.assertEqual(bucket["BucketName"], NAME + "-" + key.lower())
            self.assertTrue(all(bucket["PublicAccessBlockConfiguration"].values()))
            self.assertEqual(len(bucket["PublicAccessBlockConfiguration"]), 4)
            self.assertEqual(bucket["VersioningConfiguration"], dict(Status="Enabled"))
            self.assertEqual(
                bucket["OwnershipControls"]["Rules"][0]["ObjectOwnership"],
                "BucketOwnerEnforced",
            )
            self.assertIn("AES256", json.dumps(bucket["BucketEncryption"]))
            self.assertNotIn("Expiration", json.dumps(bucket))
            for logical in (key, key + "Policy"):
                self.assertEqual(self.resources[logical]["DeletionPolicy"], "Retain")
                self.assertEqual(
                    self.resources[logical]["UpdateReplacePolicy"], "Retain"
                )
            statements = self.props(key + "Policy")["PolicyDocument"]["Statement"]
            for rule in statements:
                self.assertEqual(
                    (rule["Effect"], rule["Action"], rule["Principal"]),
                    ("Deny", "s3:*", "*"),
                )
            self.assertEqual(
                statements[0]["Condition"], {"Bool": {"aws:SecureTransport": "false"}}
            )
        denied = self.props("VaultPolicy")["PolicyDocument"]["Statement"][1][
            "Condition"
        ]["ArnEquals"]["aws:PrincipalArn"]
        for service in ("web", "worker"):
            self.assertIn(f"arn:aws:iam::{ACCOUNT}:role/{NAME}-{service}", denied)

    def test_separate_service_roles_no_vault_or_existing_hub_policy(self):
        for logical, suffix, service in [
            ("WebRole", "web", "ecs-tasks"),
            ("WorkerRole", "worker", "ec2"),
        ]:
            role = self.props(logical)
            self.assertEqual(role["RoleName"], NAME + "-" + suffix)
            self.assertEqual(
                role["PermissionsBoundary"],
                f"arn:aws:iam::{ACCOUNT}:policy/b4hub-test-boundary",
            )
            (trust,) = role["AssumeRolePolicyDocument"]["Statement"]
            self.assertEqual(
                trust["Principal"], dict(Service=service + ".amazonaws.com")
            )
            policy = json.dumps(role["Policies"])
            self.assertIn("s3:GetBucketVersioning", policy)
            self.assertIn("s3:GetObject", policy)
            self.assertEqual("s3:PutObject" in policy, suffix == "web")
            self.assertEqual("ssmmessages:" in policy, suffix == "worker")
            for forbidden in (
                "-vault",
                "DeleteObject",
                "ObjectVersion",
                "ListBucket",
                "secretsmanager:",
                "iam:",
                "b4hub-test-task",
            ):
                self.assertNotIn(forbidden, policy)
        self.assertEqual(self.props("WorkerProfile")["Roles"], [{"Ref": "WorkerRole"}])
        self.assertNotIn("ssm:GetParameter", json.dumps(self.body))

    def test_unattached_policies_allow_only_pinned_restore_and_append(self):
        for key in ("BackupPolicy", "RestorePolicy"):
            props = self.props(key)
            for binding in ("Roles", "Users", "Groups"):
                self.assertNotIn(binding, props)
            policy = json.dumps(props["PolicyDocument"])
            self.assertIn("s3:GetObjectVersion", policy)
            self.assertIn(NAME + "-vault/beta/*.zip", policy)
            self.assertEqual("s3:PutObject" in policy, key == "BackupPolicy")
            self.assertEqual(NAME + "-data" in policy, key == "BackupPolicy")
            self.assertNotIn("Delete", policy)
            self.assertNotIn("s3:List", policy)
