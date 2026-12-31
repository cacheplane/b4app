"""Render a single attended arm64 worker inside the existing test VPC. No AWS client."""

import argparse
import json
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from infra.storage import enabled
from stack import ACCOUNT, PREFIX, REGION, ref, require, resource

AL2023 = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"


def validate_inventory(data):
    require(
        data["account"] == ACCOUNT
        and data["region"] == REGION
        and data["cluster"] == "b4hub-test"
    )
    require(re.fullmatch("vpc-[0-9a-f]{17}", data["vpc"]))
    subnets = data["subnets"]
    require(isinstance(subnets, list) and len(set(subnets)) == len(subnets) == 2)
    require(all(re.fullmatch("subnet-[0-9a-f]{17}", subnet) for subnet in subnets))
    groups = [data["databaseSecurityGroup"], data["taskSecurityGroup"]]
    require(
        groups[0] != groups[1]
        and all(re.fullmatch("sg-[0-9a-f]{17}", sg) for sg in groups)
    )
    require(
        re.fullmatch(
            f"arn:aws:elasticloadbalancing:{REGION}:{ACCOUNT}:listener/app/b4hub-test/"
            + r"[0-9a-f]{16}/[0-9a-f]{16}",
            data["listener"],
        )
    )
    require(
        re.fullmatch(
            r"b4hub-test\.[a-z0-9]+\.us-east-2\.rds\.amazonaws\.com",
            data["databaseHost"],
        )
    )
    require(
        data["executionRole"] == f"arn:aws:iam::{ACCOUNT}:role/b4hub-test-task-exec"
    )
    require(
        re.fullmatch(
            ACCOUNT
            + r"\.dkr\.ecr\.us-east-2\.amazonaws\.com/b4hub@sha256:[0-9a-f]{64}",
            data["image"],
        )
    )


def bootstrap(public_key):
    require(re.fullmatch(r"ssh-ed25519 [A-Za-z0-9+/]{68}", public_key))
    # A fallback shutdown starts before package installation. The wall-clock
    # timer also fires after a reboot. No provider or database secret in user data.
    return f"""#!/bin/bash
set -euo pipefail
umask 077
shutdown -P +210
deadline=$(date -u -d '+210 minutes' '+%Y-%m-%d %H:%M:%S UTC')
cat >/etc/systemd/system/b4-worker-cutoff.timer <<EOF
[Timer]
OnCalendar=$deadline
Persistent=true
Unit=poweroff.target
[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now b4-worker-cutoff.timer
install -d -m700 -o ec2-user -g ec2-user /home/ec2-user/.ssh
echo '{public_key}' > /home/ec2-user/.ssh/authorized_keys
chown ec2-user:ec2-user /home/ec2-user/.ssh/authorized_keys
restorecon -R /home/ec2-user/.ssh
dnf -y install docker
systemctl start docker
test "$(findmnt -n -o FSTYPE /run)" = tmpfs
install -d -m700 /run/b4beta /var/lib/pilot-build
touch /run/pilot-ready
"""


def template(name, inventory, public_key):
    require(re.fullmatch(PREFIX, name))
    validate_inventory(inventory)
    db = inventory["databaseSecurityGroup"]
    group = resource(
        "EC2::SecurityGroup",
        GroupName="b4hub-test-project-worker",
        GroupDescription="One attended beta worker, no inbound",
        VpcId=inventory["vpc"],
        SecurityGroupIngress=[],
        SecurityGroupEgress=[
            dict(IpProtocol="tcp", FromPort=443, ToPort=443, CidrIp="0.0.0.0/0"),
            dict(
                IpProtocol="tcp",
                FromPort=5432,
                ToPort=5432,
                DestinationSecurityGroupId=db,
            ),
        ],
    )
    ingress = resource(
        "EC2::SecurityGroupIngress",
        GroupId=db,
        SourceSecurityGroupId=ref("WorkerGroup"),
        IpProtocol="tcp",
        FromPort=5432,
        ToPort=5432,
        Description="PostgreSQL from the attended beta worker only",
    )
    host = resource(
        "EC2::Instance",
        ImageId=ref("Image"),
        InstanceType="t4g.medium",
        CreditSpecification={"CPUCredits": "standard"},
        IamInstanceProfile=name + "-worker",
        InstanceInitiatedShutdownBehavior="terminate",
        MetadataOptions=dict(HttpTokens="required", HttpPutResponseHopLimit=1),
        BlockDeviceMappings=[
            dict(
                DeviceName="/dev/xvda",
                Ebs=dict(
                    VolumeSize=20,
                    VolumeType="gp3",
                    Encrypted=True,
                    DeleteOnTermination=True,
                ),
            )
        ],
        NetworkInterfaces=[
            dict(
                DeviceIndex="0",
                DeleteOnTermination=True,
                AssociatePublicIpAddress=True,
                SubnetId=inventory["subnets"][0],
                GroupSet=[ref("WorkerGroup")],
            )
        ],
        Tags=[
            dict(Key="Name", Value=name + "-worker"),
            dict(Key="Purpose", Value="b4hub-test-project-worker"),
        ],
        UserData={"Fn::Base64": bootstrap(public_key)},
    )
    host["DependsOn"] = "DatabaseIngress"
    resources = dict(WorkerGroup=group, DatabaseIngress=ingress, Worker=host)
    for item in resources.values():
        item["Condition"] = "Enabled"
    return {
        "AWSTemplateFormatVersion": "2010-09-09",
        "Description": "Attended worker for the existing beta only",
        "Parameters": {
            "EnableWorker": {
                "Type": "String",
                "Default": "disabled",
                "AllowedValues": ["disabled", "enabled"],
            },
            "Image": {
                "Type": "AWS::SSM::Parameter::Value<AWS::EC2::Image::Id>",
                "Default": AL2023,
                "AllowedValues": [AL2023],
            },
        },
        "Conditions": {"Enabled": enabled("EnableWorker")},
        "Resources": resources,
        "Outputs": {
            "WorkerInstanceId": {"Condition": "Enabled", "Value": ref("Worker")},
            "WorkerSecurityGroupId": {
                "Condition": "Enabled",
                "Value": ref("WorkerGroup"),
            },
        },
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("prefix")
    parser.add_argument("inventory", type=Path)
    parser.add_argument("public_key", type=Path)
    args = parser.parse_args()
    print(
        json.dumps(
            template(
                args.prefix,
                json.loads(args.inventory.read_text()),
                args.public_key.read_text().strip(),
            ),
            indent=2,
        )
    )
