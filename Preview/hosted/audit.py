#!/usr/bin/env python3
"""Read-only post-destroy checks for one private pilot or self-service beta run."""

import argparse
import json
from pathlib import Path
import re

import pilot
from stack import ACCOUNT, BUCKETS, REGION, require


def deleted_resources(svc, state):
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
    modes = [t["Value"] for t in desc["Tags"] if t["Key"] == "Mode"]
    require(modes in ([], ["self-service-v1"]), "Unknown stack mode")
    if modes:
        expected.update(
            WorkerRole=("AWS::IAM::Role", name + "-worker"),
            WorkerHealth=("AWS::CloudWatch::Alarm", name + "-worker"),
            Database=("AWS::RDS::DBInstance", name),
        )
    else:
        require(
            not resources.keys()
            & {"Worker", "WorkerRole", "WorkerHealth", "Database", "Api", "Balancer"},
            "Missing beta mode",
        )
    for logical, (kind, physical) in expected.items():
        row = resources.get(logical, {})
        require(
            row.get("ResourceType") == kind
            and row.get("PhysicalResourceId") == physical,
            f"Unconfirmed {logical} identity",
        )

    def physical_id(logical, kind, pattern):
        row = resources.get(logical, {})
        value = row.get("PhysicalResourceId", "")
        require(
            row.get("ResourceType") == kind and re.fullmatch(pattern, value),
            f"Unconfirmed {logical} identity",
        )
        return value

    hosts = {name: physical_id("Host", "AWS::EC2::Instance", r"i-[0-9a-f]{17}")}
    if not modes:
        return hosts, None, None
    worker = physical_id("Worker", "AWS::EC2::Instance", r"i-[0-9a-f]{17}")
    require(worker != hosts[name], "Duplicate host identity")
    hosts[name + "-worker"] = worker
    api = physical_id("Api", "AWS::ApiGatewayV2::Api", r"[a-z0-9]{10}")
    balancer = physical_id(
        "Balancer",
        "AWS::ElasticLoadBalancingV2::LoadBalancer",
        f"arn:aws:elasticloadbalancing:{REGION}:{ACCOUNT}:loadbalancer/app/"
        r"[a-zA-Z0-9-]{1,32}/[a-f0-9]{16}",
    )
    return hosts, api, balancer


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


def audit_host(svc, instance, name):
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


def audit_beta(svc, state, api, balancer):
    # Check for tagged volumes even after the instance attachment disappears.
    volumes = svc("ec2").describe_volumes(
        Filters=[
            {"Name": "tag:aws:cloudformation:stack-id", "Values": [state["stack"]]}
        ]
    )
    require(
        volumes["Volumes"] == [] and not volumes.get("NextToken"),
        "Stack volume cleanup unconfirmed",
    )
    rds = svc("rds")
    name = state["name"]
    result = read(
        rds.describe_db_instances, 404, "DBInstanceNotFound", DBInstanceIdentifier=name
    )
    require(result is None, "Database still exists")
    # A direct DBInstanceIdentifier can require a live DB. Filter by the original
    # name to include retained snapshots and backups after deletion.
    for method, key in (
        (rds.describe_db_snapshots, "DBSnapshots"),
        (rds.describe_db_instance_automated_backups, "DBInstanceAutomatedBackups"),
    ):
        page = method(Filters=[{"Name": "db-instance-id", "Values": [name]}])
        require(
            page[key] == [] and not page.get("Marker"), f"{key} cleanup unconfirmed"
        )
    result = read(svc("apigatewayv2").get_api, 404, "NotFoundException", ApiId=api)
    require(result is None, "API still exists")
    result = read(
        svc("elbv2").describe_load_balancers,
        400,
        "LoadBalancerNotFound",
        LoadBalancerArns=[balancer],
    )
    require(result is None, "Load balancer still exists")


def audit(folder):
    state = json.loads((pilot.private(folder) / "state").read_text())
    svc = pilot.session()
    hosts, api, balancer = deleted_resources(svc, state)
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

    for role, instance in hosts.items():
        audit_host(svc, instance, role)
    if api:
        audit_beta(svc, state, api, balancer)
        print(
            "DELETE_COMPLETE. Three buckets absent, both hosts terminated or absent, "
            "no attached or stack-tagged volumes, roles, alarms, RDS instance, "
            "snapshots, automated backups, API or load balancer."
        )
        return
    print(
        "DELETE_COMPLETE. Three buckets absent, no live host, attached volumes, role or alarm."
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    audit(parser.parse_args().directory)
