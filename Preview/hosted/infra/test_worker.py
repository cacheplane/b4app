"""Render one existing-beta worker with synthetic inventory only."""

import json
from pathlib import Path
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from infra import storage, worker
from stack import ACCOUNT, REGION

NAME = "b4-preview-abcdef123456"
PUBLIC = "ssh-ed25519 " + "A" * 68
INVENTORY = {
    "account": ACCOUNT,
    "region": REGION,
    "cluster": "b4hub-test",
    "vpc": "vpc-" + "a" * 17,
    "subnets": ["subnet-" + n * 17 for n in ("1", "2")],
    "databaseSecurityGroup": "sg-" + "3" * 17,
    "taskSecurityGroup": "sg-" + "4" * 17,
    "listener": f"arn:aws:elasticloadbalancing:{REGION}:{ACCOUNT}:listener/app/b4hub-test/ffffffffffffffff/0123456789abcdef",
    "databaseHost": "b4hub-test.example123.us-east-2.rds.amazonaws.com",
    "executionRole": f"arn:aws:iam::{ACCOUNT}:role/b4hub-test-task-exec",
    "image": f"{ACCOUNT}.dkr.ecr.{REGION}.amazonaws.com/b4hub@sha256:" + "c" * 64,
}


class WorkerTests(unittest.TestCase):
    def setUp(self):
        self.body = worker.template(NAME, INVENTORY, PUBLIC)
        self.resources = self.body["Resources"]

    def test_wrong_environment_or_ambiguous_inventory_fails_before_render(self):
        for changes in (
            dict(account="000000000000"),
            dict(region="us-west-2"),
            dict(cluster="b4hub-prod"),
            dict(vpc="vpc-untrusted"),
            dict(subnets=[]),
            dict(subnets=INVENTORY["subnets"][:1] * 2),
            dict(databaseSecurityGroup=INVENTORY["taskSecurityGroup"]),
            dict(databaseHost="hub.b4.run"),
            dict(listener=INVENTORY["listener"].replace(ACCOUNT, "000000000000")),
            dict(image=INVENTORY["image"].split("@")[0] + ":latest"),
            dict(executionRole="admin"),
        ):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                worker.template(NAME, INVENTORY | changes, PUBLIC)
        for name, key in [
            (NAME + "-worker", PUBLIC),
            ("prod", PUBLIC),
            (NAME, PUBLIC + "\nunsafe"),
        ]:
            with self.assertRaises(ValueError):
                worker.template(name, INVENTORY, key)

    def test_only_one_disabled_worker_and_scoped_database_ingress(self):
        self.assertEqual(self.body["Parameters"]["EnableWorker"]["Default"], "disabled")
        conditions = self.body["Conditions"]["Enabled"]["Fn::And"]
        for key, value in (
            ("EnableWorker", "enabled"),
            ("AWS::AccountId", ACCOUNT),
            ("AWS::Region", REGION),
        ):
            self.assertIn({"Fn::Equals": [{"Ref": key}, value]}, conditions)
        for item in [*self.resources.values(), *self.body["Outputs"].values()]:
            self.assertEqual(item["Condition"], "Enabled")
        self.assertEqual(
            sorted(r["Type"] for r in self.resources.values()),
            [
                "AWS::EC2::Instance",
                "AWS::EC2::SecurityGroup",
                "AWS::EC2::SecurityGroupIngress",
            ],
        )
        self.assertEqual(
            set(self.body["Outputs"]), {"WorkerInstanceId", "WorkerSecurityGroupId"}
        )
        sg = self.resources["WorkerGroup"]["Properties"]
        self.assertEqual(sg["VpcId"], INVENTORY["vpc"])
        self.assertFalse(sg.get("SecurityGroupIngress"))
        self.assertEqual(
            sg["SecurityGroupEgress"],
            [
                dict(IpProtocol="tcp", FromPort=443, ToPort=443, CidrIp="0.0.0.0/0"),
                dict(
                    IpProtocol="tcp",
                    FromPort=5432,
                    ToPort=5432,
                    DestinationSecurityGroupId=INVENTORY["databaseSecurityGroup"],
                ),
            ],
        )
        db = self.resources["DatabaseIngress"]["Properties"]
        self.assertEqual(db["GroupId"], INVENTORY["databaseSecurityGroup"])
        self.assertEqual(db["SourceSecurityGroupId"], {"Ref": "WorkerGroup"})
        self.assertEqual(
            (db["IpProtocol"], db["FromPort"], db["ToPort"]), ("tcp", 5432, 5432)
        )
        self.assertNotIn("CidrIp", db)

    def test_existing_instance_profile_arm64_and_hard_stop(self):
        host = self.resources["Worker"]["Properties"]
        expected = storage.template(NAME)["Resources"]["WorkerProfile"]["Properties"][
            "InstanceProfileName"
        ]
        self.assertEqual(host["IamInstanceProfile"], expected)
        self.assertEqual(expected, NAME + "-worker")
        self.assertEqual(host["InstanceType"], "t4g.medium")
        self.assertIn("al2023-ami-kernel-default-arm64", json.dumps(self.body))
        (interface,) = host["NetworkInterfaces"]
        self.assertEqual(interface["GroupSet"], [{"Ref": "WorkerGroup"}])
        self.assertIn(interface["SubnetId"], INVENTORY["subnets"])
        self.assertEqual(
            host["MetadataOptions"],
            dict(HttpTokens="required", HttpPutResponseHopLimit=1),
        )
        (disk,) = host["BlockDeviceMappings"]
        self.assertEqual(
            disk["Ebs"],
            dict(
                Encrypted=True,
                VolumeSize=20,
                VolumeType="gp3",
                DeleteOnTermination=True,
            ),
        )
        self.assertEqual(host["InstanceInitiatedShutdownBehavior"], "terminate")
        boot = host["UserData"]["Fn::Base64"]
        self.assertLess(boot.index("shutdown -P +210"), boot.index("dnf"))
        self.assertIn("Persistent=true", boot)
        self.assertIn(PUBLIC, boot)
        subprocess.run(["/bin/bash", "-n"], input=boot, text=True, check=True)
        for forbidden in (
            "DATABASE_URL",
            "LANGSMITH",
            "ssh-rsa",
            "-vault",
            "secretsmanager:",
            "AccessKey",
            "docker login",
            INVENTORY["image"],
        ):
            self.assertNotIn(forbidden, json.dumps(self.body))
