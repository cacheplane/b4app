"""Short-lived HTTPS private beta. No DNS, existing VPC or production dependencies."""

from copy import deepcopy

import stack
from stack import resource, ref, allow


def attr(item, field):
    return {"Fn::GetAtt": [item, field]}


def gate(port, source=None):
    peer = (
        {"SourceSecurityGroupId": ref(source)}
        if source
        else {"CidrIp": "10.234.0.0/24"}
    )
    return dict(IpProtocol="tcp", FromPort=port, ToPort=port, **peer)


def group(description, inbound, outbound):
    return resource(
        "EC2::SecurityGroup",
        GroupDescription=description,
        VpcId=ref("Network"),
        SecurityGroupIngress=inbound,
        SecurityGroupEgress=outbound,
    )


def template(name, public_key):
    body = stack.template(name, public_key)
    r = body["Resources"]
    r["Network"]["Properties"]["EnableDnsHostnames"] = True
    r["Subnet"]["Properties"]["AvailabilityZone"] = "us-east-2a"
    subnets = []
    for zone, offset in [("a", 128), ("b", 192)]:
        logical = "Private" + zone.upper()
        r[logical] = resource(
            "EC2::Subnet",
            VpcId=ref("Network"),
            AvailabilityZone="us-east-2" + zone,
            CidrBlock=f"10.234.0.{offset}/26",
        )
        subnets.append(ref(logical))
    r["LinkGroup"] = group("Gateway to internal listener", [], [gate(80)])
    r["BalancerGroup"] = group(
        "Private listener", [gate(80, "LinkGroup")], [gate(8083)]
    )
    r["WorkerGroup"] = deepcopy(r["Firewall"])
    r["Firewall"]["Properties"].update(
        GroupDescription="Private app ingress",
        SecurityGroupIngress=[gate(8083, "BalancerGroup")],
    )
    for host in ["WorkerGroup", "Firewall"]:
        r[host]["Properties"]["SecurityGroupEgress"].append(gate(5432))
    r["DatabaseGroup"] = group(
        "Only the two beta services",
        [gate(5432, "Firewall"), gate(5432, "WorkerGroup")],
        [gate(5432)],
    )
    r["DatabaseSubnets"] = resource(
        "RDS::DBSubnetGroup", DBSubnetGroupDescription="Private beta", SubnetIds=subnets
    )
    r["Database"] = resource(
        "RDS::DBInstance",
        DBInstanceIdentifier=name,
        DBInstanceClass="db.t4g.micro",
        DBSubnetGroupName=ref("DatabaseSubnets"),
        VPCSecurityGroups=[ref("DatabaseGroup")],
        PubliclyAccessible=False,
        StorageEncrypted=True,
        StorageType="gp3",
        AllocatedStorage="20",
        Engine="postgres",
        EngineVersion="17",
        MasterUsername="beta_admin",
        ManageMasterUserPassword=True,
        MultiAZ=False,
        BackupRetentionPeriod=7,
        DeleteAutomatedBackups=True,
    )
    # This stack is explicitly disposable, including RDS and the independent recovery rehearsal.
    r["Database"].update(DeletionPolicy="Delete", UpdateReplacePolicy="Delete")
    r["WorkerRole"] = deepcopy(r["Role"])
    r["WorkerRole"]["Properties"]["RoleName"] = name + "-worker"
    for role in ("Role", "WorkerRole"):
        policy = r[role]["Properties"]["Policies"][0]["PolicyDocument"]
        # Carry forward only the SSM transport. Neither host gets vault or version-delete access.
        arn = "arn:aws:s3:::" + name
        objects = ["s3:GetObject"]
        if role == "Role":
            objects.append("s3:PutObject")
        policy["Statement"] = [
            policy["Statement"][0],
            allow("s3:GetObject", arn + "-stage/runtime.tgz"),
            allow("s3:GetBucketVersioning", arn + "-data"),
            allow(objects, arn + "-data/*"),
        ]
    r["WorkerProfile"] = resource("IAM::InstanceProfile", Roles=[ref("WorkerRole")])
    r["Worker"] = deepcopy(r["Host"])
    r["Worker"]["Properties"]["IamInstanceProfile"] = ref("WorkerProfile")
    r["Worker"]["Properties"]["NetworkInterfaces"][0]["GroupSet"] = [ref("WorkerGroup")]
    r["Host"]["Properties"]["InstanceType"] = "t4g.small"
    r["WorkerHealth"] = deepcopy(r["Health"])
    r["WorkerHealth"]["Properties"].update(
        AlarmName=name + "-worker",
        Dimensions=[dict(Name="InstanceId", Value=ref("Worker"))],
    )
    r["Balancer"] = resource(
        "ElasticLoadBalancingV2::LoadBalancer",
        Scheme="internal",
        Type="application",
        SecurityGroups=[ref("BalancerGroup")],
        Subnets=subnets,
    )
    r["Web"] = resource(
        "ElasticLoadBalancingV2::TargetGroup",
        VpcId=ref("Network"),
        Protocol="HTTP",
        Port=8083,
        HealthCheckPath="/readyz",
        HealthCheckIntervalSeconds=10,
        HealthyThresholdCount=2,
        Targets=[dict(Id=ref("Host"))],
        TargetGroupAttributes=[
            dict(Key="deregistration_delay.timeout_seconds", Value="5")
        ],
    )
    r["Listener"] = resource(
        "ElasticLoadBalancingV2::Listener",
        LoadBalancerArn=ref("Balancer"),
        Port=80,
        Protocol="HTTP",
        DefaultActions=[dict(Type="forward", TargetGroupArn=ref("Web"))],
    )
    r["Link"] = resource(
        "ApiGatewayV2::VpcLink",
        Name=name,
        SecurityGroupIds=[ref("LinkGroup")],
        SubnetIds=subnets,
    )
    r["Api"] = resource("ApiGatewayV2::Api", Name=name, ProtocolType="HTTP")
    r["Integration"] = resource(
        "ApiGatewayV2::Integration",
        ApiId=ref("Api"),
        IntegrationType="HTTP_PROXY",
        ConnectionType="VPC_LINK",
        ConnectionId=ref("Link"),
        IntegrationMethod="ANY",
        IntegrationUri=ref("Listener"),
        PayloadFormatVersion="1.0",
        TimeoutInMillis=29000,
        RequestParameters={"overwrite:path": "$request.path"},
    )
    for index, route in enumerate(ROUTES):
        r[f"Route{index}"] = resource(
            "ApiGatewayV2::Route",
            ApiId=ref("Api"),
            RouteKey=route,
            Target={"Fn::Join": ["", ["integrations/", ref("Integration")]]},
        )
    r["StageApi"] = resource(
        "ApiGatewayV2::Stage",
        ApiId=ref("Api"),
        StageName="$default",
        AutoDeploy=True,
        DefaultRouteSettings=dict(ThrottlingBurstLimit=40, ThrottlingRateLimit=20),
        RouteSettings={
            "POST /v1/enroll": dict(ThrottlingBurstLimit=4, ThrottlingRateLimit=1)
        },
    )
    r["StageApi"]["DependsOn"] = [f"Route{i}" for i in range(len(ROUTES))]
    body["Outputs"].update(
        Worker={"Value": ref("Worker")},
        Endpoint={"Value": attr("Api", "ApiEndpoint")},
        Database={"Value": attr("Database", "Endpoint.Address")},
        RootSecret={"Value": attr("Database", "MasterUserSecret.SecretArn")},
    )
    return body


ROUTES = (
    "GET /hosted-beta",
    "GET /readyz",
    "POST /v1/enroll",
    "GET /v1/me",
    "PUT /v1/me/profile",
    "GET /v1/devices",
    "DELETE /v1/devices/self",
    "DELETE /v1/sessions/self",
    "GET /v1/changes",
    "POST /v1/changes",
    "GET /v1/snapshot",
    "GET /v1/projects/{path+}",
    "POST /v1/projects/{path+}",
    "GET /v1/phone/status",
)
