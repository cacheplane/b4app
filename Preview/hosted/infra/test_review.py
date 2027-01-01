"""Synthetic change sets. Never connect to a cloud account."""

import copy
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from infra import review
from infra.test_integration import DATA, ORG, OWNER, IMAGE
from infra.test_worker import NAME, PUBLIC
from stack import ACCOUNT, REGION


def sample(kind="projects"):
    template = review.expected(kind, NAME, DATA, IMAGE, ORG, OWNER, PUBLIC)
    name = NAME + "-" + kind
    arn = f"arn:aws:cloudformation:{REGION}:{ACCOUNT}:"
    params = []
    for key, setting in template["Parameters"].items():
        item = dict(ParameterKey=key, ParameterValue="enabled")
        if key == "Image":
            item.update(
                ParameterValue=setting["Default"], ResolvedValue="ami-" + "a" * 17
            )
        params.append(item)
    changes = [
        dict(
            Type="Resource",
            ResourceChange=dict(
                Action="Add", LogicalResourceId=k, ResourceType=v["Type"]
            ),
        )
        for k, v in template["Resources"].items()
    ]
    change = dict(
        StackId=arn + f"stack/{name}/{uuid4()}",
        StackName=name,
        ChangeSetName=name,
        Capabilities=(
            ["CAPABILITY_NAMED_IAM"] if kind in ("operator", "storage") else []
        ),
        ChangeSetId=arn + f"changeSet/{name}/{uuid4()}",
        Status="CREATE_COMPLETE",
        ExecutionStatus="AVAILABLE",
        Changes=changes,
        Parameters=params,
    )
    return template, change


def pending_stack(change):
    return {
        "Stacks": [
            dict(
                StackName=change["StackName"],
                StackId=change["StackId"],
                StackStatus="REVIEW_IN_PROGRESS",
            )
        ]
    }


class ReviewTests(unittest.TestCase):
    def test_only_the_same_new_pending_stack_is_eligible(self):
        _, change = sample()
        export = pending_stack(change)
        record = export["Stacks"][0]
        review.pending(change, export)
        for override in [
            dict(StackStatus="CREATE_COMPLETE"),
            dict(StackId=sample()[1]["StackId"]),
            dict(StackName="b4hub-test"),
            dict(ChangeSetId="another"),
            dict(RoleARN="other"),
            dict(Tags=[{"Key": "unexpected"}]),
            dict(ParentId="nested"),
            dict(EnableTerminationProtection=True),
        ]:
            with self.subTest(override=override), self.assertRaises(ValueError):
                review.pending(change, {"Stacks": [record | override]})
        for bad in [[], [record, record]]:
            with self.assertRaises(ValueError):
                review.pending(change, {"Stacks": bad})
        with self.assertRaises(ValueError):
            review.pending(change, export | {"NextToken": "more"})

    def test_offline_command_checks_the_exported_body_and_arn(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            inputs = [root / n for n in ("inventory", "original", "changes")]
            key = root / "id.pub"
            key.write_text(PUBLIC)
            for kind in review.KINDS:
                template, change = sample(kind)
                stack = root / "stack"
                stack.write_text(json.dumps(pending_stack(change)))
                for path, data in zip(inputs, (DATA, template, change)):
                    path.write_text(json.dumps(data))
                cmd = [
                    sys.executable,
                    "-B",
                    review.__file__,
                    kind,
                    NAME,
                    *inputs,
                    "--stack",
                    stack,
                    "--change-set-id",
                    change["ChangeSetId"],
                    "--image",
                    IMAGE,
                    "--org",
                    ORG,
                    "--owner",
                    OWNER,
                    "--public-key",
                    key,
                ]
                result = subprocess.run(
                    cmd, capture_output=True, check=True, timeout=10
                )
                self.assertEqual(
                    json.loads(result.stdout)["additions"], len(change["Changes"])
                )
                self.assertNotIn(DATA["databaseHost"].encode(), result.stdout)
                stack.write_text(json.dumps(pending_stack(sample(kind)[1])))
                self.assertEqual(subprocess.run(cmd, capture_output=True).returncode, 1)
                stack.write_text(json.dumps(pending_stack(change)))
            inputs[1].write_text('{"secret":"never-echo","secret":"duplicate"}')
            bad = subprocess.run(cmd, capture_output=True, timeout=10)
            self.assertEqual(bad.returncode, 1)
            self.assertEqual(bad.stdout, b"")
            self.assertNotIn(b"never-echo", bad.stderr)

    def test_review_complete_additions_and_costs(self):
        for kind in review.KINDS:
            template, change = sample(kind)
            change["Changes"].reverse()
            self.assertEqual(
                review.review(NAME, kind, template, change, change["ChangeSetId"]),
                len(change["Changes"]),
            )
        budget = review.estimate()
        self.assertEqual(budget["modeledCents"], 29)
        self.assertEqual(budget["reservationCents"], 30)
        self.assertEqual(budget["stopNewWorkCents"], 100)
        self.assertEqual(budget["trialCents"], 200)

    def test_reject_incomplete_replaced_or_wrong_scope(self):
        template, change = sample()
        for key, value in [
            ("StackId", change["StackId"].replace(ACCOUNT, "111111111111")),
            ("ChangeSetId", change["ChangeSetId"].replace(REGION, "us-west-2")),
            ("StackName", "b4hub-test"),
            ("ChangeSetName", "other"),
            ("Capabilities", ["CAPABILITY_NAMED_IAM"]),
            ("Tags", [{"Key": "unexpected"}]),
            ("RootChangeSetId", "nested"),
            ("NextToken", "more"),
            ("NotificationARNs", ["unapproved"]),
            ("RoleARN", "different"),
            ("RollbackConfiguration", {"RollbackTriggers": ["other"]}),
            ("RollbackConfiguration", {"MonitoringTimeInMinutes": 180}),
            ("ImportExistingResources", True),
            ("ExecutionStatus", "OBSOLETE"),
            ("Status", "CREATE_IN_PROGRESS"),
            ("Parameters", []),
            ("Changes", change["Changes"][:-1]),
            ("Changes", change["Changes"] * 2),
        ]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                review.review(
                    NAME,
                    "projects",
                    template,
                    change | {key: value},
                    change["ChangeSetId"],
                )
        for action in [
            dict(Action="Remove"),
            dict(Action="Modify"),
            dict(Replacement="True"),
            dict(ResourceType="AWS::RDS::DBInstance"),
            dict(PhysicalResourceId="old"),
        ]:
            bad = copy.deepcopy(change)
            bad["Changes"][0]["ResourceChange"].update(action)
            with self.assertRaises(ValueError):
                review.review(NAME, "projects", template, bad, change["ChangeSetId"])

    def test_refuse_modified_template_or_parameter(self):
        template, change = sample("worker")
        for key in ["ParameterValue", "ResolvedValue"]:
            bad = copy.deepcopy(change)
            bad["Parameters"][-1][key] = "unapproved"
            with self.assertRaises(ValueError):
                review.review(NAME, "worker", template, bad, change["ChangeSetId"])
        bad = copy.deepcopy(template)
        bad["Resources"]["Worker"]["Properties"]["InstanceType"] = "t4g.large"
        with self.assertRaises(ValueError):
            review.match_template(template, bad)
        with self.assertRaises(ValueError):
            review.review(
                NAME,
                "worker",
                template,
                change | {"Parameters": change["Parameters"] * 2},
                change["ChangeSetId"],
            )

    def test_paired_review_refuses_unexpected_change_set_id(self):
        template, change = sample()
        with self.assertRaises(ValueError):
            review.review(
                NAME,
                "projects",
                template,
                change,
                change["ChangeSetId"].rsplit("/", 1)[0] + "/" + str(uuid4()),
            )
