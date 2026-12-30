"""Render a disabled storage integration for the existing test Hub. No AWS client."""

import argparse
import json
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from stack import ACCOUNT, PREFIX, REGION, allow, ref, require, resource

IAM = f"arn:aws:iam::{ACCOUNT}:"
BOUNDARY = IAM + "policy/b4hub-test-boundary"
METADATA = ["s3:GetBucketVersioning", "s3:GetBucketPublicAccessBlock"]


def policy(*statements):
    return {"Version": "2012-10-17", "Statement": list(statements)}


def append_object(path):
    return dict(
        allow("s3:PutObject", path),
        Condition={
            "StringEquals": {
                "s3:x-amz-server-side-encryption": "AES256",
                "s3:if-none-match": "*",
            }
        },
    )


def buckets(resources, name, suffix):
    logical = suffix.title()
    bucket = f"{name}-{suffix}"
    arn = "arn:aws:s3:::" + bucket
    resources[logical] = resource(
        "S3::Bucket",
        BucketName=bucket,
        OwnershipControls={"Rules": [{"ObjectOwnership": "BucketOwnerEnforced"}]},
        BucketEncryption={
            "ServerSideEncryptionConfiguration": [
                {"ServerSideEncryptionByDefault": {"SSEAlgorithm": "AES256"}}
            ]
        },
        VersioningConfiguration={"Status": "Enabled"},
        PublicAccessBlockConfiguration=dict(
            BlockPublicAcls=True,
            IgnorePublicAcls=True,
            BlockPublicPolicy=True,
            RestrictPublicBuckets=True,
        ),
    )
    deny = dict(Effect="Deny", Principal="*", Action="s3:*", Resource=[arn, arn + "/*"])
    statements = [dict(deny, Condition={"Bool": {"aws:SecureTransport": "false"}})]
    if suffix == "vault":
        # Keep the vault outside both runtime roles even if a later policy widens access.
        statements.append(
            dict(
                deny,
                Condition={
                    "ArnEquals": {
                        "aws:PrincipalArn": [
                            IAM + "role/" + name + "-" + role
                            for role in ("web", "worker")
                        ]
                    }
                },
            )
        )
    resources[logical + "Policy"] = resource(
        "S3::BucketPolicy", Bucket=ref(logical), PolicyDocument=policy(*statements)
    )
    for key in (logical, logical + "Policy"):
        resources[key].update(DeletionPolicy="Retain", UpdateReplacePolicy="Retain")
    return arn


def role(name, principal, statements):
    trust = dict(
        Effect="Allow", Action="sts:AssumeRole", Principal={"Service": principal}
    )
    if principal == "ecs-tasks.amazonaws.com":
        trust["Condition"] = {
            "StringEquals": {"aws:SourceAccount": ACCOUNT},
            "ArnLike": {"aws:SourceArn": f"arn:aws:ecs:{REGION}:{ACCOUNT}:*"},
        }
    return resource(
        "IAM::Role",
        RoleName=name,
        PermissionsBoundary=BOUNDARY,
        AssumeRolePolicyDocument=policy(trust),
        Policies=[dict(PolicyName="beta-projects", PolicyDocument=policy(*statements))],
    )


def enabled(parameter):
    return {
        "Fn::And": [
            {"Fn::Equals": [ref(parameter), "enabled"]},
            {"Fn::Equals": [ref("AWS::AccountId"), ACCOUNT]},
            {"Fn::Equals": [ref("AWS::Region"), REGION]},
        ]
    }


def template(name):
    require(re.fullmatch(PREFIX, name), "Expected a dedicated beta resource prefix")
    resources = {}
    data = buckets(resources, name, "data")
    vault = buckets(resources, name, "vault")
    objects = data + "/*/*/*/*"
    archives = vault + "/beta/*.zip"
    reads = [allow("s3:GetBucketVersioning", data), allow("s3:GetObject", objects)]
    resources["WebRole"] = role(
        name + "-web", "ecs-tasks.amazonaws.com", [*reads, append_object(objects)]
    )
    resources["WorkerRole"] = role(
        name + "-worker",
        "ec2.amazonaws.com",
        [
            *reads,
            # Only the managed-instance heartbeat and Session Manager transport.
            allow(
                [
                    "ssm:UpdateInstanceInformation",
                    "ssmmessages:CreateControlChannel",
                    "ssmmessages:CreateDataChannel",
                    "ssmmessages:OpenControlChannel",
                    "ssmmessages:OpenDataChannel",
                ]
            ),
        ],
    )
    resources["WorkerProfile"] = resource(
        "IAM::InstanceProfile",
        InstanceProfileName=name + "-worker",
        Roles=[ref("WorkerRole")],
    )
    # Operator bindings require separate review. Neither policy grants deletion.
    restore = [allow(METADATA, vault), allow("s3:GetObjectVersion", archives)]
    resources["RestorePolicy"] = resource(
        "IAM::ManagedPolicy", PolicyDocument=policy(*restore)
    )
    resources["BackupPolicy"] = resource(
        "IAM::ManagedPolicy",
        PolicyDocument=policy(
            *restore,
            allow(METADATA, data),
            allow("s3:GetObject", objects),
            append_object(archives),
        ),
    )
    for item in resources.values():
        item["Condition"] = "Enabled"
    outputs = dict(
        DataBucketName=ref("Data"),
        VaultBucketName=ref("Vault"),
        WebTaskRoleArn={"Fn::GetAtt": ["WebRole", "Arn"]},
        WorkerRoleArn={"Fn::GetAtt": ["WorkerRole", "Arn"]},
        WorkerInstanceProfile=ref("WorkerProfile"),
        BackupPolicyArn=ref("BackupPolicy"),
        RestorePolicyArn=ref("RestorePolicy"),
    )
    return {
        "AWSTemplateFormatVersion": "2010-09-09",
        "Description": "Project storage and runtime roles for the existing beta only",
        "Parameters": {
            "EnableStorage": {
                "Type": "String",
                "Default": "disabled",
                "AllowedValues": ["disabled", "enabled"],
            }
        },
        "Conditions": {"Enabled": enabled("EnableStorage")},
        "Resources": resources,
        "Outputs": {k: dict(Condition="Enabled", Value=v) for k, v in outputs.items()},
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "prefix", help="Approved b4-preview-<12 lowercase hexadecimal digits> prefix"
    )
    print(json.dumps(template(parser.parse_args().prefix), indent=2))
