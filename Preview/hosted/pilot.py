#!/usr/bin/env python3
"""Operator CLI. Never provision on import, on push, or with default credentials."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import time
import uuid

from stack import ACCOUNT, BUCKETS, PREFIX, PROFILE, PURPOSE, REGION, require, template

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
# Both launchers contend for one CloudFormation name. Resource names still
# include a unique run ID, and all subsequent operations use the full stack ARN.
BETA_STACK = "b4-preview-beta"
HUB = "b4hub-test"


def session():
    import boto3
    from botocore.config import Config

    require(
        not any(k.startswith("AWS_") for k in os.environ), "Clear AWS overrides first"
    )
    client = boto3.Session(profile_name=PROFILE, region_name=REGION)

    def service(name):
        return client.client(name, config=Config(ignore_configured_endpoint_urls=True))

    require(
        service("sts").get_caller_identity()["Account"] == ACCOUNT, "Wrong AWS account"
    )
    return service


def identity(state):
    require(re.fullmatch(PREFIX, state["name"]))
    require(
        re.fullmatch(
            f"arn:aws:cloudformation:{REGION}:{ACCOUNT}:stack/"
            + f"(?:{state['name']}|{BETA_STACK})"
            + "/[a-f0-9-]{36}",
            state["stack"],
        )
    )
    require(str(uuid.UUID(state["project"])) == state["project"])


def private(path):
    require(path.is_absolute() and path.resolve() == path and ROOT not in path.parents)
    st = path.stat()
    require(path.is_dir() and st.st_uid == os.geteuid() and st.st_mode & 0o777 == 0o700)
    return path


def inventory(client, operation, key, token):
    require(client.meta.region_name == REGION, "Wrong inventory region")
    seen = set()
    params = {}
    while True:
        page = getattr(client, operation)(**params)
        require(isinstance(page[key], list), "Incomplete beta inventory")
        yield from page[key]
        if token not in page:
            return
        cursor = page[token]
        require(
            isinstance(cursor, str) and cursor and cursor not in seen,
            "Incomplete beta inventory",
        )
        seen.add(cursor)
        params[token] = cursor


def require_empty_beta(svc):
    """Inspect only the test session. Never adopt, replace or remove a live Hub."""
    occupied = (
        "Beta already exists. Use its operator records. Do not provision a second beta."
    )
    for row in inventory(
        svc("cloudformation"), "list_stacks", "StackSummaries", "NextToken"
    ):
        require(
            row["StackStatus"] == "DELETE_COMPLETE"
            or not row["StackName"].startswith("b4-preview-"),
            occupied,
        )
    for arn in inventory(svc("ecs"), "list_clusters", "clusterArns", "nextToken"):
        require(arn.startswith(f"arn:aws:ecs:{REGION}:{ACCOUNT}:cluster/"))
        require(arn.split("/")[-1] != HUB, occupied)
    for db in inventory(svc("rds"), "describe_db_instances", "DBInstances", "Marker"):
        name = db["DBInstanceIdentifier"]
        require(name != HUB and not name.startswith("b4-preview-"), occupied)


def prepare(svc, folder, *, render=template, mode=None):
    require(not any(folder.iterdir()), "Use an empty, private run directory")
    require_empty_beta(svc)
    name = "b4-preview-" + secrets.token_hex(6)
    subprocess.run(
        ["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "", "-f", folder / "id"],
        check=True,
    )
    body = json.dumps(render(name, (folder / "id.pub").read_text().strip()))
    cf = svc("cloudformation")
    cf.validate_template(TemplateBody=body)
    state = {"name": name, "project": str(uuid.uuid4()), "started": int(time.time())}
    print("Creating", BETA_STACK, "for", name, "in the test account", flush=True)
    # Persist the random name before any write. A lost create reply needs inspection.
    (folder / "intent").write_text(name)
    state["stack"] = cf.create_stack(
        StackName=BETA_STACK,
        TemplateBody=body,
        Capabilities=["CAPABILITY_NAMED_IAM"],
        TimeoutInMinutes=30 if mode else 15,
        OnFailure="DELETE",
        Tags=[{"Key": "Purpose", "Value": PURPOSE}, {"Key": "Name", "Value": name}]
        + ([{"Key": "Mode", "Value": mode}] if mode else []),
    )["StackId"]
    (folder / "state").write_text(json.dumps(state))
    identity(state)
    cf.get_waiter("stack_create_complete").wait(
        StackName=state["stack"],
        WaiterConfig={"Delay": 8, "MaxAttempts": 235 if mode else 120},
    )
    print("Stack ready. Run connect next.")


def inspect_stack(svc, state):
    identity(state)
    desc = svc("cloudformation").describe_stacks(StackName=state["stack"])["Stacks"][0]
    # Older trials used the random resource prefix as their stack name too.
    require(
        desc["StackName"] == state["stack"].split("/")[1]
        and desc["StackId"] == state["stack"]
    )
    tags = {t["Key"]: t["Value"] for t in desc["Tags"]}
    require(tags.get("Purpose") == PURPOSE and tags.get("Name") == state["name"])
    return desc


def connect(svc, instance, folder):
    ssm = svc("ssm")
    for _ in range(70):
        rows = ssm.describe_instance_information(
            Filters=[{"Key": "InstanceIds", "Values": [instance]}]
        )["InstanceInformationList"]
        if len(rows) == 1 and rows[0]["PingStatus"] == "Online":
            break
        time.sleep(5)
    else:
        raise TimeoutError("Instance did not register")
    # Read only the public host key through authenticated SSM. Never trust first SSH use.
    command = ssm.send_command(
        InstanceIds=[instance],
        DocumentName="AWS-RunShellScript",
        Parameters={
            "commands": [
                "cloud-init status --wait >/dev/null; test -f /run/pilot-ready && cat /etc/ssh/ssh_host_ed25519_key.pub"
            ]
        },
    )["Command"]["CommandId"]
    for _ in range(70):
        time.sleep(4)
        try:
            record = ssm.get_command_invocation(InstanceId=instance, CommandId=command)
        except ssm.exceptions.InvocationDoesNotExist:
            continue
        if record["Status"] == "Success":
            key = " ".join(record["StandardOutputContent"].split()[:2])
            require(re.fullmatch(r"ssh-ed25519 [A-Za-z0-9+/]{68}", key))
            (folder / "hosts").write_text(f"{instance} {key}\n")
            return
        require(
            record["Status"] in ("Pending", "InProgress", "Delayed"),
            "Check cloud-init and Docker",
        )
    raise TimeoutError("Host bootstrap timed out")


def ssh(folder, instance, forward=False):
    require(re.fullmatch(r"i-[0-9a-f]{17}", instance))
    proxy = f"aws --profile {PROFILE} --region {REGION} ssm start-session --document-name AWS-StartSSHSession --parameters portNumber=22 --target %h"
    return [
        "ssh",
        "-F",
        "/dev/null",
        "-o",
        "BatchMode=yes",
        "-o",
        "IdentitiesOnly=yes",
        "-o",
        "ForwardAgent=no",
        "-o",
        "StrictHostKeyChecking=yes",
        "-o",
        "UserKnownHostsFile=" + str(folder / "hosts"),
        "-o",
        "ProxyCommand=" + proxy,
        "-o",
        "ServerAliveInterval=20",
        "-i",
        folder / "id",
        *(
            [
                "-N",
                "-o",
                "ExitOnForwardFailure=yes",
                "-L",
                "127.0.0.1:18083:127.0.0.1:8083",
            ]
            if forward
            else []
        ),
        "ec2-user@" + instance,
    ]


def stop(svc, state, folder):
    require(
        not (folder / "provider-pending").exists(),
        "Reconcile provider inventory before removing its ledger",
    )
    # Never take a bucket name, role, instance or resource filter from the operator.
    cf = svc("cloudformation")
    s3 = svc("s3")
    stack = state["stack"]
    resources = cf.list_stack_resources(StackName=stack)["StackResourceSummaries"]
    owned = {
        r["LogicalResourceId"]: r["PhysicalResourceId"]
        for r in resources
        if r["ResourceType"] == "AWS::S3::Bucket"
        and r["ResourceStatus"] == "CREATE_COMPLETE"
    }
    require(
        owned == {suffix.title(): state["name"] + "-" + suffix for suffix in BUCKETS}
    )
    for bucket in owned.values():
        target = dict(Bucket=bucket, ExpectedBucketOwner=ACCOUNT)
        tags = s3.get_bucket_tagging(**target)["TagSet"]
        require(
            any(
                t["Key"] == "aws:cloudformation:stack-id" and t["Value"] == stack
                for t in tags
            )
        )
    for bucket in owned.values():
        target = dict(Bucket=bucket, ExpectedBucketOwner=ACCOUNT)
        while True:
            page = s3.list_object_versions(**target, MaxKeys=500)
            objects = [
                {"Key": x["Key"], "VersionId": x["VersionId"]}
                for kind in ["Versions", "DeleteMarkers"]
                for x in page.get(kind, [])
            ]
            if not objects:
                break
            require(
                not s3.delete_objects(
                    **target, Delete={"Objects": objects, "Quiet": True}
                ).get("Errors")
            )
    cf.delete_stack(StackName=stack)
    finish(svc, state, folder)


def finish(svc, state, folder):
    stack = state["stack"]
    cf = svc("cloudformation")
    cf.get_waiter("stack_delete_complete").wait(
        StackName=stack, WaiterConfig={"Delay": 8, "MaxAttempts": 225}
    )
    require(inspect_stack(svc, state)["StackStatus"] == "DELETE_COMPLETE")
    for path in ("id", "id.pub", "hosts", "fixture.json"):
        (folder / path).unlink(missing_ok=True)
    print("DELETE_COMPLETE, local session keys and synthetic tokens removed")


def stage(svc, folder, state, remote):
    artifact = private(folder.parent) / "runtime.tgz"
    images = (folder.parent / "images").read_text().strip()
    require(re.fullmatch(r"sha256:[a-f0-9]{64} sha256:[a-f0-9]{64}", images))
    with artifact.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    bucket = state["name"] + "-stage"
    svc("s3").upload_file(
        str(artifact),
        bucket,
        "runtime.tgz",
        ExtraArgs={"ExpectedBucketOwner": ACCOUNT, "ServerSideEncryption": "AES256"},
    )
    command = f"sudo bash -s -- {bucket} {digest} {state['project']} {ACCOUNT} {images}"
    subprocess.run(
        remote + [command], input=(HERE / "launch.sh").read_bytes(), check=True
    )


def run(args):
    os.umask(0o077)
    folder = private(args.directory)
    svc = session()
    if args.action == "up":
        return prepare(svc, folder)
    state = json.loads((folder / "state").read_text())
    desc = inspect_stack(svc, state)
    if args.action == "status":
        print(
            desc["StackStatus"],
            "elapsed minutes",
            round((time.time() - state["started"]) / 60, 1),
        )
        return
    if args.action == "destroy" and desc["StackStatus"] in (
        "DELETE_IN_PROGRESS",
        "DELETE_COMPLETE",
    ):
        return finish(svc, state, folder)
    require(
        not any(t["Key"] == "Mode" for t in desc["Tags"]),
        "Use the matching operator CLI",
    )
    require(desc["StackStatus"] == "CREATE_COMPLETE")
    if args.action == "destroy":
        return stop(svc, state, folder)
    instance = next(
        o["OutputValue"] for o in desc["Outputs"] if o["OutputKey"] == "Instance"
    )
    if args.action == "connect":
        return connect(svc, instance, folder)
    remote = ssh(folder, instance)
    if args.action == "stage":
        return stage(svc, folder, state, remote)
    if args.action == "tunnel":
        command = ssh(folder, instance, True)
        os.execvp("ssh", command)
    require(args.action in ACTIONS)
    if args.action in ("provider", "simulate"):
        require(
            time.time() - state["started"] < 120 * 60, "Insufficient cleanup window"
        )
    command = remote + [
        "sudo docker exec -i b4-pilot bash hosted/actions.sh " + args.action
    ]
    if args.action == "fixture":
        raw = subprocess.check_output(command, stdin=subprocess.DEVNULL)
        value = json.loads(raw)
        require(
            set(value)
            == {"token", "readerToken", "owner", "readerDevice", "device", "hubUrl"}
        )
        value["hubUrl"] = "http://127.0.0.1:18083"
        (folder / "fixture.json").write_text(json.dumps(value))
    elif args.action in ("provider", "cleanup"):
        require(not sys.stdin.isatty(), "Pipe the key and workspace through stdin")
        pending = folder / "provider-pending"
        if args.action == "provider":
            pending.touch(exist_ok=False)
        subprocess.run(command, check=True)
        pending.unlink(missing_ok=True)
    elif args.action == "enroll":
        require(not sys.stdout.isatty(), "Pipe directly to the hosted Mac join command")
        subprocess.run(command, check=True, stdin=subprocess.DEVNULL)
    else:
        subprocess.run(command, check=True, stdin=subprocess.DEVNULL)


ACTIONS = ("fixture", "provider", "simulate", "cleanup", "recover", "enroll", "health")
if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    parser.add_argument(
        "action",
        choices=("up", "status", "connect", "stage", "tunnel", "destroy", *ACTIONS),
    )
    args = parser.parse_args()
    try:
        run(args)
    except subprocess.CalledProcessError as error:
        sys.exit(
            f"Pilot {args.action} failed (exit {error.returncode}). Preserve the original run directory."
        )
