"""Projects share the existing test network and authentication service only."""

from pathlib import Path
import sys
import unittest
from unittest.mock import Mock
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from infra import integration as web
from infra.test_worker import INVENTORY, NAME
from stack import ACCOUNT, REGION

DATA = dict(INVENTORY, databaseReference=web.SECRET + "aBc123")
IMAGE = web.REPO + "e" * 64
ORG, OWNER = str(uuid4()), str(uuid4())


def clients():
    ecs, alb, rds = services = [Mock() for _ in range(3)]
    for service in services:
        service.meta.region_name = REGION
    ecs.describe_services.return_value = dict(
        failures=[],
        services=[
            dict(
                clusterArn=f"arn:aws:ecs:{REGION}:{ACCOUNT}:cluster/b4hub-test",
                serviceName="b4hub-test-hub",
                status="ACTIVE",
                desiredCount=1,
                runningCount=1,
                pendingCount=0,
                taskDefinition="task",
                networkConfiguration=dict(
                    awsvpcConfiguration=dict(
                        subnets=DATA["subnets"],
                        securityGroups=[DATA["taskSecurityGroup"]],
                        assignPublicIp="ENABLED",
                    )
                ),
                loadBalancers=[
                    dict(
                        containerName="hub", containerPort=8080, targetGroupArn="target"
                    )
                ],
            )
        ],
    )
    ecs.describe_task_definition.return_value = dict(
        taskDefinition=dict(
            executionRoleArn=DATA["executionRole"],
            containerDefinitions=[
                dict(
                    name="hub",
                    image=DATA["image"],
                    secrets=[
                        dict(name="DATABASE_URL", valueFrom=DATA["databaseReference"]),
                        dict(name="SECRET_KEY", valueFrom="ignored"),
                    ],
                )
            ],
        )
    )
    alb.describe_target_groups.return_value = dict(
        TargetGroups=[dict(VpcId=DATA["vpc"], LoadBalancerArns=["lb"])]
    )
    alb.describe_listeners.return_value = dict(
        Listeners=[
            dict(
                Port=443,
                Protocol="HTTPS",
                ListenerArn=DATA["listener"],
                DefaultActions=[dict(Type="forward", TargetGroupArn="target")],
            )
        ]
    )
    alb.describe_rules.return_value = dict(Rules=[dict(IsDefault=True)])
    rds.describe_db_instances.return_value = dict(
        DBInstances=[
            dict(
                DBInstanceIdentifier="b4hub-test",
                Engine="postgres",
                Endpoint=dict(Address=DATA["databaseHost"], Port=5432),
                DBInstanceStatus="available",
                PubliclyAccessible=False,
                StorageEncrypted=True,
                DBSubnetGroup=dict(VpcId=DATA["vpc"]),
                VpcSecurityGroups=[
                    dict(VpcSecurityGroupId=DATA["databaseSecurityGroup"])
                ],
            )
        ]
    )
    return dict(ecs=ecs, elbv2=alb, rds=rds)


class Integration(unittest.TestCase):
    def test_discovery_is_read_only_and_confined(self):
        services = clients()
        self.assertEqual(web.discover(services.__getitem__), DATA)
        for client in services.values():
            for call in client.method_calls:
                self.assertTrue(call[0].startswith("describe_"))
        services["elbv2"].describe_rules.return_value["Rules"].append(
            dict(IsDefault=False)
        )
        with self.assertRaises(ValueError):
            web.discover(services.__getitem__)
        services = clients()
        services["rds"].describe_db_instances.return_value["DBInstances"][0][
            "PubliclyAccessible"
        ] = True
        with self.assertRaises(ValueError):
            web.discover(services.__getitem__)

    def test_shared_stack_cannot_replace_the_hub(self):
        body = web.template(NAME, DATA, IMAGE, ORG, OWNER)
        self.assertEqual(body["Parameters"]["EnableProjects"]["Default"], "disabled")
        resources = body["Resources"]
        self.assertEqual(set(resources), {"Task", "Route", "Projects", "Service"})
        self.assertTrue(
            all(obj["Condition"] == "Enabled" for obj in resources.values())
        )
        for key, value in (
            ("EnableProjects", "enabled"),
            ("AWS::AccountId", ACCOUNT),
            ("AWS::Region", REGION),
        ):
            self.assertIn(
                {"Fn::Equals": [{"Ref": key}, value]},
                body["Conditions"]["Enabled"]["Fn::And"],
            )
        task = resources["Task"]["Properties"]
        (container,) = task["ContainerDefinitions"]
        self.assertEqual(container["Image"], IMAGE)
        self.assertEqual(
            container["Secrets"],
            [dict(Name="DATABASE_URL", ValueFrom=DATA["databaseReference"])],
        )
        self.assertEqual(container["EntryPoint"], ["bash", "hosted/shared-web.sh"])
        self.assertEqual(task["RuntimePlatform"]["CpuArchitecture"], "ARM64")
        self.assertTrue(task["TaskRoleArn"].endswith(NAME + "-web"))
        service = resources["Service"]["Properties"]
        self.assertEqual(service["ServiceName"], "b4hub-test-projects")
        self.assertEqual(service["Cluster"], "b4hub-test")
        self.assertEqual(service["DesiredCount"], 1)
        self.assertEqual(
            resources["Route"]["Properties"]["Conditions"],
            [
                dict(Field="host-header", Values=["hub.test.b4.run"]),
                dict(
                    Field="path-pattern",
                    Values=["/hosted-beta", "/v1/projects/*", "/v1/phone/status"],
                ),
            ],
        )

    def test_refuses_other_environments_secrets_and_images(self):
        for changes in (
            dict(cluster="b4hub-prod"),
            dict(region="us-west-2"),
            dict(
                databaseReference=web.SECRET.replace(
                    "database-url", "database-admin-url"
                )
                + "aBc123"
            ),
        ):
            with self.assertRaises(ValueError):
                web.template(NAME, DATA | changes, IMAGE, ORG, OWNER)
        for image in ("latest", DATA["image"], IMAGE.replace(ACCOUNT, "123456789012")):
            with self.assertRaises(ValueError):
                web.template(NAME, DATA, image, ORG, OWNER)
        with self.assertRaises(ValueError):
            web.template(NAME, DATA, IMAGE, ORG, "00000000-0000-0000-0000-000000000000")
