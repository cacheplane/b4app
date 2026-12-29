"""Mock-only checks for the post-destroy audit. No SDK or profile required."""

import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, call, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import audit
import stack

NAME = "b4-preview-012345abcdef"
UUID = "12101210-1210-4210-8210-121012101210"
ARN = f"arn:aws:cloudformation:{stack.REGION}:{stack.ACCOUNT}:stack/{NAME}/{UUID}"
INSTANCE = "i-0123456789abcdef0"


class ClientError(Exception):
    def __init__(self, status, code):
        self.response = {
            "ResponseMetadata": {"HTTPStatusCode": status},
            "Error": {"Code": code},
        }


class AuditTests(unittest.TestCase):
    def setUp(self):
        self.folder = Path(self.enterContext(TemporaryDirectory())).resolve()
        (self.folder / "state").write_text(
            json.dumps(dict(stack=ARN, name=NAME, project=UUID))
        )
        self.enterContext(
            patch.dict(
                sys.modules,
                {"botocore.exceptions": SimpleNamespace(ClientError=ClientError)},
            )
        )
        self.printed = self.enterContext(patch("builtins.print"))
        self.api = Mock()
        self.enterContext(
            patch.object(
                audit.pilot,
                "session",
                return_value=lambda service: getattr(self.api, service),
            )
        )
        self.desc = dict(
            StackId=ARN,
            StackName=NAME,
            StackStatus="DELETE_COMPLETE",
            Tags=[
                dict(Key="Name", Value=NAME),
                dict(Key="Purpose", Value=stack.PURPOSE),
            ],
        )
        self.api.cloudformation.describe_stacks.return_value = {"Stacks": [self.desc]}
        template = stack.template(NAME, "ssh-ed25519 " + "A" * 68)
        self.rows = {}
        for logical, item in template["Resources"].items():
            props = item["Properties"]
            self.rows[logical] = dict(
                LogicalResourceId=logical,
                ResourceType=item["Type"],
                ResourceStatus="DELETE_COMPLETE",
                PhysicalResourceId=next(
                    (
                        props[k]
                        for k in ("BucketName", "RoleName", "AlarmName")
                        if k in props
                    ),
                    logical,
                ),
            )
        self.rows["Host"]["PhysicalResourceId"] = INSTANCE
        self.page = {"StackResourceSummaries": list(self.rows.values())}
        self.api.cloudformation.list_stack_resources.return_value = self.page
        self.api.s3.head_bucket.side_effect = ClientError(404, "404")
        self.host = dict(InstanceId=INSTANCE, State={"Name": "terminated"})
        self.api.ec2.describe_instances.return_value = {
            "Reservations": [{"Instances": [self.host]}]
        }
        self.api.ec2.describe_volumes.return_value = {"Volumes": []}
        self.api.iam.get_role.side_effect = ClientError(404, "NoSuchEntity")
        self.api.cloudwatch.describe_alarms.return_value = {
            "MetricAlarms": [],
            "CompositeAlarms": [],
        }

    def test_only_scoped_read_calls(self):
        audit.audit(self.folder)
        self.assertEqual(
            self.api.mock_calls,
            [
                call.cloudformation.describe_stacks(StackName=ARN),
                call.cloudformation.list_stack_resources(StackName=ARN),
                *[
                    call.s3.head_bucket(
                        Bucket=f"{NAME}-{suffix}", ExpectedBucketOwner=stack.ACCOUNT
                    )
                    for suffix in ("data", "vault", "stage")
                ],
                call.ec2.describe_instances(InstanceIds=[INSTANCE]),
                call.ec2.describe_volumes(
                    Filters=[dict(Name="attachment.instance-id", Values=[INSTANCE])]
                ),
                call.iam.get_role(RoleName=NAME),
                call.cloudwatch.describe_alarms(
                    AlarmNames=[NAME], AlarmTypes=["MetricAlarm", "CompositeAlarm"]
                ),
            ],
        )
        self.printed.assert_called_once()

    def test_rejects_wrong_or_incomplete_stack_before_resource_queries(self):
        for row, fields in [
            (self.desc, dict(StackStatus="DELETE_IN_PROGRESS")),
            (self.desc, dict(StackId=ARN + "0")),
            (self.desc, dict(Tags=[])),
            (self.page, dict(NextToken="next")),
            (self.page, dict(StackResourceSummaries=[])),
            (self.rows["Network"], dict(ResourceStatus="DELETE_SKIPPED")),
            (self.rows["Stage"], dict(PhysicalResourceId="other")),
            (self.rows["Host"], dict(PhysicalResourceId="")),
            (self.rows["Health"], dict(ResourceType="AWS::IAM::Role")),
        ]:
            with (
                self.subTest(fields=fields),
                patch.dict(row, fields),
                self.assertRaises(ValueError),
            ):
                audit.audit(self.folder)
        self.api.s3.head_bucket.assert_not_called()
        self.api.ec2.describe_instances.assert_not_called()
        self.printed.assert_not_called()

    def expect_refusal(self, method, response, error):
        with self.subTest(method=method, response=response):
            original = method.side_effect
            try:
                method.side_effect = [response]
                with self.assertRaises(error):
                    audit.audit(self.folder)
                self.printed.assert_not_called()
            finally:
                method.side_effect = original

    def test_permission_errors_never_prove_absence(self):
        for method in [
            self.api.s3.head_bucket,
            self.api.ec2.describe_instances,
            self.api.iam.get_role,
        ]:
            self.expect_refusal(method, ClientError(403, "AccessDenied"), ClientError)
        self.expect_refusal(
            self.api.s3.head_bucket, ClientError(404, "Unknown"), ClientError
        )

    def test_existing_resources_prevent_confirmation(self):
        for method, response in [
            (self.api.s3.head_bucket, {}),
            (self.api.iam.get_role, {"Role": {}}),
            (self.api.ec2.describe_volumes, {"Volumes": [{}]}),
            (self.api.ec2.describe_volumes, {"Volumes": [], "NextToken": "next"}),
            (
                self.api.ec2.describe_instances,
                {"Reservations": [], "NextToken": "next"},
            ),
            (self.api.cloudwatch.describe_alarms, {"MetricAlarms": [{}]}),
            (self.api.cloudwatch.describe_alarms, {"CompositeAlarms": [{}]}),
        ]:
            self.expect_refusal(method, response, ValueError)
        self.host["State"]["Name"] = "stopped"
        with self.assertRaises(ValueError):
            audit.audit(self.folder)
        self.printed.assert_not_called()

    def test_expired_termination_record_still_requires_volume_check(self):
        self.api.ec2.describe_instances.side_effect = ClientError(
            400, "InvalidInstanceID.NotFound"
        )
        audit.audit(self.folder)
        self.api.ec2.describe_volumes.assert_called_once()
        self.api.ec2.describe_volumes.return_value = {"Volumes": [{}]}
        with self.assertRaises(ValueError):
            audit.audit(self.folder)
        self.printed.assert_called_once()


if __name__ == "__main__":
    unittest.main()
