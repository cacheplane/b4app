"""Throwaway single-operator lab. This module does not issue AWS requests."""

import re

ACCOUNT = "355069727528"  # Infra/envs/test only
REGION = "us-east-2"
PROFILE = "b4hub-test"
PREFIX = r"b4-preview-[0-9a-f]{12}"
PURPOSE = "b4-private-preview-drill"
BUCKETS = ("data", "vault", "stage")


def require(ok, message="Hosted drill precondition failed"):
    if not ok:
        raise ValueError(message)


def resource(kind, **props):
    return {"Type": "AWS::" + kind, "Properties": props}


def ref(name):
    return {"Ref": name}


def allow(actions, targets="*"):
    return {"Effect": "Allow", "Action": actions, "Resource": targets}


def template(name, public_key):
    require(re.fullmatch(PREFIX, name))
    require(re.fullmatch(r"ssh-ed25519 [A-Za-z0-9+/]{68}", public_key))
    # An SSM tunnel is the only path in. The IP is for outbound HTTPS.
    items = {
        "Network": resource(
            "EC2::VPC", CidrBlock="10.234.0.0/24", EnableDnsSupport=True
        ),
        "Gateway": resource("EC2::InternetGateway"),
        "Attachment": resource(
            "EC2::VPCGatewayAttachment",
            VpcId=ref("Network"),
            InternetGatewayId=ref("Gateway"),
        ),
        "Table": resource("EC2::RouteTable", VpcId=ref("Network")),
        "Route": resource(
            "EC2::Route",
            RouteTableId=ref("Table"),
            DestinationCidrBlock="0.0.0.0/0",
            GatewayId=ref("Gateway"),
        ),
        "Subnet": resource(
            "EC2::Subnet", CidrBlock="10.234.0.0/25", VpcId=ref("Network")
        ),
        "Connection": resource(
            "EC2::SubnetRouteTableAssociation",
            RouteTableId=ref("Table"),
            SubnetId=ref("Subnet"),
        ),
        "Firewall": resource(
            "EC2::SecurityGroup",
            GroupDescription="SSM only, no inbound rules",
            VpcId=ref("Network"),
            SecurityGroupEgress=[
                dict(IpProtocol="tcp", FromPort=443, ToPort=443, CidrIp="0.0.0.0/0")
            ],
        ),
    }
    items["Route"]["DependsOn"] = "Attachment"
    grants = [
        allow(
            [
                "ssm:UpdateInstanceInformation",
                "ssmmessages:CreateControlChannel",
                "ssmmessages:CreateDataChannel",
                "ssmmessages:OpenControlChannel",
                "ssmmessages:OpenDataChannel",
            ]
        ),
    ]
    for suffix in BUCKETS:
        logical = suffix.title()
        bucket = f"{name}-{suffix}"
        arn = "arn:aws:s3:::" + bucket
        items[logical] = resource(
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
            LifecycleConfiguration={
                "Rules": [
                    {
                        "Id": "aborted",
                        "Status": "Enabled",
                        "AbortIncompleteMultipartUpload": {"DaysAfterInitiation": 1},
                    }
                ]
            },
        )
        items[logical + "Policy"] = resource(
            "S3::BucketPolicy",
            Bucket=ref(logical),
            PolicyDocument={
                "Version": "2012-10-17",
                "Statement": [
                    dict(
                        Effect="Deny",
                        Principal="*",
                        Action="s3:*",
                        Resource=[arn, arn + "/*"],
                        Condition={"Bool": {"aws:SecureTransport": "false"}},
                    )
                ],
            },
        )
        if suffix == "stage":
            grants.append(allow("s3:GetObject", arn + "/runtime.tgz"))
        else:
            grants.extend(
                [
                    allow(
                        [
                            "s3:GetBucketVersioning",
                            "s3:GetBucketPublicAccessBlock",
                            "s3:GetBucketLocation",
                            "s3:ListBucketVersions",
                        ],
                        arn,
                    ),
                    allow(
                        [
                            "s3:GetObject",
                            "s3:GetObjectVersion",
                            "s3:PutObject",
                            "s3:DeleteObjectVersion",
                        ],
                        arn + "/*",
                    ),
                ]
            )

    items["Role"] = resource(
        "IAM::Role",
        RoleName=name,
        AssumeRolePolicyDocument={
            "Version": "2012-10-17",
            "Statement": [
                {
                    "Effect": "Allow",
                    "Principal": {"Service": "ec2.amazonaws.com"},
                    "Action": "sts:AssumeRole",
                }
            ],
        },
        Policies=[
            {
                "PolicyName": "pilot",
                "PolicyDocument": {"Version": "2012-10-17", "Statement": grants},
            }
        ],
    )
    items["Profile"] = resource("IAM::InstanceProfile", Roles=[ref("Role")])
    # Public material only. Do not log credentials, bootstrap tokens or application data.
    boot = f"""#!/bin/bash
set -eu
shutdown -P +210
install -d -m 700 -o ec2-user -g ec2-user /home/ec2-user/.ssh
echo '{public_key}' > /home/ec2-user/.ssh/authorized_keys
chown ec2-user:ec2-user /home/ec2-user/.ssh/authorized_keys
chmod 600 /home/ec2-user/.ssh/authorized_keys
restorecon -R /home/ec2-user/.ssh
dnf -y install docker
systemctl start docker
install -d -m 700 /var/lib/pilot-build
touch /run/pilot-ready
"""
    items["Host"] = resource(
        "EC2::Instance",
        InstanceType="t4g.medium",
        ImageId=ref("Image"),
        IamInstanceProfile=ref("Profile"),
        InstanceInitiatedShutdownBehavior="terminate",
        CreditSpecification={"CPUCredits": "standard"},
        BlockDeviceMappings=[
            dict(
                DeviceName="/dev/xvda",
                Ebs=dict(
                    Encrypted=True,
                    VolumeSize=20,
                    VolumeType="gp3",
                    DeleteOnTermination=True,
                ),
            )
        ],
        NetworkInterfaces=[
            dict(
                DeviceIndex="0",
                AssociatePublicIpAddress=True,
                SubnetId=ref("Subnet"),
                GroupSet=[ref("Firewall")],
            )
        ],
        MetadataOptions={"HttpTokens": "required", "HttpPutResponseHopLimit": 1},
        UserData={"Fn::Base64": boot},
    )
    items["Host"]["DependsOn"] = ["Route", "Connection"] + [
        s.title() + "Policy" for s in BUCKETS
    ]
    items["Health"] = resource(
        "CloudWatch::Alarm",
        AlarmName=name,
        Namespace="AWS/EC2",
        MetricName="StatusCheckFailed",
        Dimensions=[{"Name": "InstanceId", "Value": ref("Host")}],
        Period=60,
        EvaluationPeriods=2,
        Statistic="Maximum",
        Threshold=0,
        ComparisonOperator="GreaterThanThreshold",
        TreatMissingData="missing",
    )
    return {
        "AWSTemplateFormatVersion": "2010-09-09",
        "Parameters": {
            "Image": {
                "Type": "AWS::SSM::Parameter::Value<AWS::EC2::Image::Id>",
                "Default": "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64",
            }
        },
        "Resources": items,
        "Outputs": {"Instance": {"Value": ref("Host")}},
    }
