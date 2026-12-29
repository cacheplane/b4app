#!/usr/bin/env python3
"""Read-only post-destroy checks for one private pilot run."""

import argparse
import json
from pathlib import Path
import re

import pilot
from stack import ACCOUNT, BUCKETS, require


def deleted_host(svc, state):
    desc = pilot.inspect_stack(svc, state)
    require(desc["StackStatus"] == "DELETE_COMPLETE", "Stack deletion unconfirmed")
    page = svc("cloudformation").list_stack_resources(StackName=state["stack"])
    # This fixed-size template fits one page. Never certify a partial response.
    require(not page.get("NextToken"), "Incomplete stack inventory")
    rows = page["StackResourceSummaries"]
    resources = {r["LogicalResourceId"]: r for r in rows}
    require(len(resources) == len(rows), "Ambiguous stack inventory")
    require(
        all(r["ResourceStatus"] == "DELETE_COMPLETE" for r in rows),
        "A stack resource was retained or failed to delete",
    )
    name = state["name"]
    expected = {
        "Role": ("AWS::IAM::Role", name),
        "Health": ("AWS::CloudWatch::Alarm", name),
        **{s.title(): ("AWS::S3::Bucket", f"{name}-{s}") for s in BUCKETS},
    }
    for logical, (kind, physical) in expected.items():
        row = resources.get(logical, {})
        require(
            row.get("ResourceType") == kind
            and row.get("PhysicalResourceId") == physical,
            f"Unconfirmed {logical} identity",
        )
    host = resources.get("Host", {})
    instance = host.get("PhysicalResourceId", "")
    require(
        host.get("ResourceType") == "AWS::EC2::Instance"
        and re.fullmatch(r"i-[0-9a-f]{17}", instance),
        "Unconfirmed host identity",
    )
    return instance


def read(method, status, *missing_codes, **kwargs):
    """Treat only a service-specific, explicit absence as a missing resource."""
    from botocore.exceptions import ClientError

    try:
        return method(**kwargs)
    except ClientError as error:
        response = error.response
        if (
            response["ResponseMetadata"]["HTTPStatusCode"] == status
            and response["Error"]["Code"] in missing_codes
        ):
            return None
        raise


def audit(folder):
    state = json.loads((pilot.private(folder) / "state").read_text())
    svc = pilot.session()
    instance = deleted_host(svc, state)
    name = state["name"]
    s3 = svc("s3")
    for suffix in BUCKETS:
        result = read(
            s3.head_bucket,
            404,
            "404",
            "NoSuchBucket",
            Bucket=f"{name}-{suffix}",
            ExpectedBucketOwner=ACCOUNT,
        )
        require(result is None, f"The {suffix} bucket still exists")

    ec2 = svc("ec2")
    result = read(
        ec2.describe_instances,
        400,
        "InvalidInstanceID.NotFound",
        InstanceIds=[instance],
    )
    if result is not None:
        require(not result.get("NextToken"), "Incomplete instance response")
    if result is not None and result["Reservations"]:
        hosts = [h for row in result["Reservations"] for h in row["Instances"]]
        require(
            len(hosts) == 1
            and hosts[0]["InstanceId"] == instance
            and hosts[0]["State"]["Name"] == "terminated",
            "Instance termination unconfirmed",
        )
    volumes = ec2.describe_volumes(
        Filters=[{"Name": "attachment.instance-id", "Values": [instance]}]
    )
    require(
        volumes["Volumes"] == [] and not volumes.get("NextToken"),
        "Volume cleanup unconfirmed",
    )
    role = read(svc("iam").get_role, 404, "NoSuchEntity", RoleName=name)
    require(role is None, "Instance role still exists")
    alarms = svc("cloudwatch").describe_alarms(
        AlarmNames=[name], AlarmTypes=["MetricAlarm", "CompositeAlarm"]
    )
    require(
        not alarms.get("MetricAlarms")
        and not alarms.get("CompositeAlarms")
        and not alarms.get("NextToken"),
        "Alarm cleanup unconfirmed",
    )
    print(
        "DELETE_COMPLETE. Three buckets absent, no live host, attached volumes, role or alarm."
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    audit(parser.parse_args().directory)
