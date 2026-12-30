import json
import unittest
from beta_stack import template, ROUTES


class TestBeta(unittest.TestCase):
    def setUp(self):
        self.items = template("b4-preview-abcdef123456", "ssh-ed25519 " + "A" * 68)[
            "Resources"
        ]

    def test_edge(self):
        self.assertIn("GET /readyz", ROUTES)
        self.assertIn("POST /v1/enroll", ROUTES)
        self.assertNotIn("DELETE /v1/me", ROUTES)
        self.assertNotIn("ANY", " ".join(ROUTES))
        self.assertEqual(self.items["Balancer"]["Properties"]["Scheme"], "internal")
        self.assertEqual(
            self.items["WorkerGroup"]["Properties"].get("SecurityGroupIngress", []), []
        )
        for item in self.items.values():
            if item["Type"] == "AWS::EC2::SecurityGroup":
                for rule in item["Properties"].get("SecurityGroupIngress", []):
                    self.assertIn("SourceSecurityGroupId", rule)

    def test_runtime_isolation(self):
        for key in ("Role", "WorkerRole"):
            policy = json.dumps(self.items[key])
            for forbidden in (
                "-vault",
                "DeleteObject",
                "secretsmanager:",
                "ListBucket",
                "ObjectVersion",
            ):
                self.assertNotIn(forbidden, policy)
            self.assertEqual("s3:PutObject" in policy, key == "Role")
        db = self.items["Database"]["Properties"]
        self.assertTrue(db["StorageEncrypted"] and db["ManageMasterUserPassword"])
        self.assertFalse(db["PubliclyAccessible"])
        self.assertGreaterEqual(db["BackupRetentionPeriod"], 7)
        for host in ("Host", "Worker"):
            self.assertEqual(
                self.items[host]["Properties"]["MetadataOptions"]["HttpTokens"],
                "required",
            )
            self.assertIn(
                "shutdown -P +210",
                self.items[host]["Properties"]["UserData"]["Fn::Base64"],
            )
