"""Discover the existing test Hub or render its disabled projects service. Never apply."""

import argparse
import json
from pathlib import Path
import re
import sys
from uuid import UUID

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from infra.storage import enabled
from infra.worker import validate_inventory
from pilot import HUB, session
from stack import ACCOUNT, REGION, PREFIX, resource, ref, require

HOST = "hub.test.b4.run"
ROUTES = ["/hosted-beta", "/v1/projects/*", "/v1/phone/status"]
REPO = f"{ACCOUNT}.dkr.ecr.{REGION}.amazonaws.com/b4hub@sha256:"
SECRET = f"arn:aws:secretsmanager:{REGION}:{ACCOUNT}:secret:b4hub/database-url-"


def verify(data):
    validate_inventory(data)
    require(
        re.fullmatch(re.escape(SECRET) + "[a-zA-Z0-9]{6}", data["databaseReference"]),
        "Expected only the test app database URL reference",
    )


def discover(svc):
    """Select resources through the existing service, never through arbitrary IDs."""
    ecs, alb, rds = (svc(key) for key in ("ecs", "elbv2", "rds"))
    require(all(c.meta.region_name == REGION for c in (ecs, alb, rds)))
    result = ecs.describe_services(cluster=HUB, services=[HUB + "-hub"])
    require(not result["failures"])
    (service,) = result["services"]
    require(
        service["clusterArn"] == f"arn:aws:ecs:{REGION}:{ACCOUNT}:cluster/{HUB}"
        and service["serviceName"] == HUB + "-hub"
        and service["status"] == "ACTIVE"
        and service["desiredCount"] == service["runningCount"] > 0
        and service["pendingCount"] == 0,
        "Test Hub must be stable",
    )
    network = service["networkConfiguration"]["awsvpcConfiguration"]
    (task_group,) = network["securityGroups"]
    require(network["assignPublicIp"] == "ENABLED")
    (mapping,) = service["loadBalancers"]
    require(mapping["containerPort"] == 8080)
    (target,) = alb.describe_target_groups(TargetGroupArns=[mapping["targetGroupArn"]])[
        "TargetGroups"
    ]
    (lb,) = target["LoadBalancerArns"]
    listeners = alb.describe_listeners(LoadBalancerArn=lb)
    require("NextMarker" not in listeners)
    (listener,) = [
        item
        for item in listeners["Listeners"]
        if item["Port"] == 443 and item["Protocol"] == "HTTPS"
    ]
    rules = alb.describe_rules(ListenerArn=listener["ListenerArn"])
    require(
        "NextMarker" not in rules
        and len(rules["Rules"]) == 1
        and rules["Rules"][0]["IsDefault"],
        "Review existing listener rules before adding routes",
    )
    (action,) = listener["DefaultActions"]
    require(
        action["Type"] == "forward"
        and action["TargetGroupArn"] == mapping["targetGroupArn"]
    )
    (db,) = rds.describe_db_instances(DBInstanceIdentifier=HUB)["DBInstances"]
    # Infra bootstraps b4hub after creation. RDS omits DBName in that case.
    require(
        db["DBInstanceIdentifier"] == HUB
        and db.get("DBName", "b4hub") == "b4hub"
        and db["Engine"] == "postgres"
        and db["Endpoint"]["Port"] == 5432
        and db["DBInstanceStatus"] == "available"
        and not db["PubliclyAccessible"]
        and db["StorageEncrypted"]
        and target["VpcId"] == db["DBSubnetGroup"]["VpcId"],
        "Expected the existing private test database",
    )
    (db_group,) = db["VpcSecurityGroups"]
    task = ecs.describe_task_definition(taskDefinition=service["taskDefinition"])[
        "taskDefinition"
    ]
    (container,) = [
        c for c in task["containerDefinitions"] if c["name"] == mapping["containerName"]
    ]
    (secret,) = [
        s["valueFrom"] for s in container["secrets"] if s["name"] == "DATABASE_URL"
    ]
    data = dict(
        account=ACCOUNT,
        region=REGION,
        cluster=HUB,
        vpc=target["VpcId"],
        subnets=sorted(network["subnets"]),
        databaseSecurityGroup=db_group["VpcSecurityGroupId"],
        taskSecurityGroup=task_group,
        listener=listener["ListenerArn"],
        databaseHost=db["Endpoint"]["Address"],
        databaseReference=secret,
        executionRole=task["executionRoleArn"],
        image=container["image"],
    )
    verify(data)
    return data


def template(name, data, image, org, owner):
    verify(data)
    require(re.fullmatch(PREFIX, name))
    require(
        re.fullmatch(re.escape(REPO) + "[0-9a-f]{64}", image)
        and image != data["image"],
        "Supply the reviewed projects image digest, distinct from the live Hub",
    )
    for value in (org, owner):
        require(str(UUID(value)) == value and UUID(value).int != 0)
    env = dict(
        AWS_REGION=REGION,
        B4_PREVIEW_BUCKET=name + "-data",
        B4HUB_INVITED_ORG=org,
        B4HUB_INVITED_OWNER=owner,
    )
    container = dict(
        Name="projects",
        Image=image,
        EntryPoint=["bash", "hosted/shared-web.sh"],
        Essential=True,
        PortMappings=[dict(ContainerPort=8080, Protocol="tcp")],
        Environment=[dict(Name=k, Value=v) for k, v in env.items()],
        Secrets=[dict(Name="DATABASE_URL", ValueFrom=data["databaseReference"])],
        LinuxParameters={"InitProcessEnabled": True},
    )
    resources = dict(
        Task=resource(
            "ECS::TaskDefinition",
            Family=HUB + "-projects",
            Cpu="256",
            Memory="512",
            NetworkMode="awsvpc",
            RequiresCompatibilities=["FARGATE"],
            ExecutionRoleArn=data["executionRole"],
            TaskRoleArn=f"arn:aws:iam::{ACCOUNT}:role/{name}-web",
            RuntimePlatform=dict(
                CpuArchitecture="ARM64", OperatingSystemFamily="LINUX"
            ),
            ContainerDefinitions=[container],
        ),
        Projects=resource(
            "ElasticLoadBalancingV2::TargetGroup",
            VpcId=data["vpc"],
            TargetType="ip",
            Port=8080,
            Protocol="HTTP",
            HealthCheckPath="/hosted-beta",
            HealthyThresholdCount=2,
            Matcher={"HttpCode": "200"},
        ),
        Route=resource(
            "ElasticLoadBalancingV2::ListenerRule",
            ListenerArn=data["listener"],
            Priority=410,
            Conditions=[
                dict(Field="host-header", Values=[HOST]),
                dict(Field="path-pattern", Values=ROUTES),
            ],
            Actions=[dict(Type="forward", TargetGroupArn=ref("Projects"))],
        ),
        Service=resource(
            "ECS::Service",
            Cluster=HUB,
            ServiceName=HUB + "-projects",
            LaunchType="FARGATE",
            DesiredCount=1,
            TaskDefinition=ref("Task"),
            HealthCheckGracePeriodSeconds=90,
            DeploymentConfiguration=dict(
                DeploymentCircuitBreaker=dict(Enable=True, Rollback=True),
                MaximumPercent=100,
                MinimumHealthyPercent=0,
            ),
            NetworkConfiguration=dict(
                AwsvpcConfiguration=dict(
                    AssignPublicIp="ENABLED",
                    SecurityGroups=[data["taskSecurityGroup"]],
                    Subnets=data["subnets"],
                )
            ),
            LoadBalancers=[
                dict(
                    ContainerName="projects",
                    ContainerPort=8080,
                    TargetGroupArn=ref("Projects"),
                )
            ],
        ),
    )
    resources["Service"]["DependsOn"] = "Route"
    for item in resources.values():
        item["Condition"] = "Enabled"
    return {
        "AWSTemplateFormatVersion": "2010-09-09",
        "Description": "Projects only, attached to the existing beta Hub",
        "Parameters": {
            "EnableProjects": dict(
                Type="String", Default="disabled", AllowedValues=["disabled", "enabled"]
            )
        },
        "Conditions": {"Enabled": enabled("EnableProjects")},
        "Resources": resources,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    actions.add_parser("check")
    actions.add_parser("inventory")
    render = actions.add_parser("render")
    render.add_argument("prefix")
    render.add_argument("inventory", type=Path)
    render.add_argument("image")
    render.add_argument("org")
    render.add_argument("owner")
    args = parser.parse_args()
    if args.action == "render":
        body = template(
            args.prefix,
            json.loads(args.inventory.read_text()),
            args.image,
            args.org,
            args.owner,
        )
    else:
        body = discover(session())
        if args.action == "check":
            body = dict(
                host=HOST,
                cluster=HUB,
                subnets=len(body["subnets"]),
                routesAvailable=True,
            )
    print(json.dumps(body, indent=2))
