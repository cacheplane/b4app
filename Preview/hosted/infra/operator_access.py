"""Render a disabled test-only tunnel and one v2 worker login. Never connect."""

import argparse
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import sys
from uuid import UUID

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from infra import integration, storage
from pilot import private
from stack import ACCOUNT, PREFIX, REGION, allow, ref, require, resource
import window


def template(name, data, image):
    integration.verify(data)
    require(re.fullmatch(PREFIX, name))
    require(re.fullmatch(re.escape(integration.REPO) + "[0-9a-f]{64}", image))
    require(image != data["image"])
    # The normal Hub execution role can retrieve sign-in and master secrets.
    # Use only image-pull permissions here. The task gets only SSM channels.
    principal = "ecs-tasks.amazonaws.com"
    pull = storage.role(
        name + "-operator-pull",
        principal,
        [
            allow("ecr:GetAuthorizationToken"),
            allow(
                [
                    "ecr:BatchCheckLayerAvailability",
                    "ecr:BatchGetImage",
                    "ecr:GetDownloadUrlForLayer",
                ],
                f"arn:aws:ecr:{REGION}:{ACCOUNT}:repository/b4hub",
            ),
        ],
    )
    transport = storage.role(
        name + "-operator",
        principal,
        [
            allow(
                [
                    "ssmmessages:CreateControlChannel",
                    "ssmmessages:CreateDataChannel",
                    "ssmmessages:OpenControlChannel",
                    "ssmmessages:OpenDataChannel",
                ]
            )
        ],
    )
    db = data["databaseSecurityGroup"]
    resources = dict(
        PullRole=pull,
        TransportRole=transport,
        OperatorGroup=resource(
            "EC2::SecurityGroup",
            GroupDescription="Attended test database transport only",
            VpcId=data["vpc"],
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
        ),
        DatabaseIngress=resource(
            "EC2::SecurityGroupIngress",
            GroupId=db,
            SourceSecurityGroupId=ref("OperatorGroup"),
            IpProtocol="tcp",
            FromPort=5432,
            ToPort=5432,
        ),
        Task=resource(
            "ECS::TaskDefinition",
            Family=name + "-operator",
            Cpu="256",
            Memory="512",
            NetworkMode="awsvpc",
            RequiresCompatibilities=["FARGATE"],
            ExecutionRoleArn={"Fn::GetAtt": ["PullRole", "Arn"]},
            TaskRoleArn={"Fn::GetAtt": ["TransportRole", "Arn"]},
            RuntimePlatform=dict(
                CpuArchitecture="ARM64", OperatingSystemFamily="LINUX"
            ),
            ContainerDefinitions=[
                dict(
                    Name="tunnel",
                    Essential=True,
                    Image=image,
                    EntryPoint=["/usr/bin/sleep", "900"],
                    LinuxParameters={"InitProcessEnabled": True},
                )
            ],
        ),
    )
    for item in resources.values():
        item["Condition"] = "Enabled"
    return {
        "AWSTemplateFormatVersion": "2010-09-09",
        "Description": "One-off test Hub operator transport, no service",
        "Parameters": {
            "EnableOperator": dict(
                Type="String", Default="disabled", AllowedValues=["disabled", "enabled"]
            )
        },
        "Conditions": {"Enabled": storage.enabled("EnableOperator")},
        "Resources": resources,
        "Outputs": {
            key: dict(Condition="Enabled", Value=ref(key))
            for key in ("Task", "OperatorGroup")
        },
    }


def prepare(name, data, image, org, owner):
    """Install before the first backup, without issuing a project offer."""
    return {
        "operator.json": json.dumps(template(name, data, image), indent=2) + "\n",
        "install.sql": window.install_sql(data, org, owner),
    }


def check_access(*, revoked=False):
    # Inspect actual ACLs, including PUBLIC and grant options. A partial
    # list of known sensitive columns would miss new Hub tables.
    expected = ",\n            ".join(
        f"('{table}'::regclass, '{action}', '{column}')"
        for table, action, columns in window.WORKER_GRANTS
        for column in columns.split(",")
    )
    wanted = (
        "SELECT NULL::regclass, NULL::text, NULL::text WHERE false"
        if revoked
        else "VALUES\n            " + expected
    )
    return f"""
    IF EXISTS (
        WITH expected(rel, action, col) AS ({wanted}), objects AS (
            SELECT oid, relowner, relacl FROM pg_class
            WHERE relnamespace IN ('public'::regnamespace,'b4projects'::regnamespace,'b4beta'::regnamespace)
        ), grants AS (
            SELECT oid AS rel, '' AS col, relowner, relacl AS acl FROM objects
            UNION ALL
            SELECT o.oid, a.attname::text, o.relowner, a.attacl
            FROM objects o JOIN pg_attribute a ON a.attrelid=o.oid WHERE a.attacl IS NOT NULL
        ), observed AS (
            SELECT rel, privilege_type AS action, col, is_grantable, grantee
            FROM grants, LATERAL aclexplode(acl)
            WHERE grantee IN (0,'b4preview_worker'::regrole)
        )
        SELECT 1 FROM observed FULL JOIN expected USING (rel, action, col)
        WHERE observed.rel IS NULL OR expected.rel IS NULL OR is_grantable OR grantee=0
        UNION ALL SELECT 1 FROM objects WHERE relowner='b4preview_worker'::regrole
        UNION ALL SELECT 1 FROM pg_namespace, LATERAL aclexplode(nspacl)
            WHERE nspname IN ('b4projects','b4beta')
              AND (grantee=0 OR (grantee='b4preview_worker'::regrole AND is_grantable))
    ) THEN RAISE EXCEPTION 'Unexpected worker privileges'; END IF;
"""


def render(name, data, image, grant):
    task = template(name, data, image)
    require(grant["offer"] == window.PROJECT and grant["id"] != grant["project"])
    for key in ("id", "org", "owner", "project", "workspace"):
        value = grant[key]
        require(
            isinstance(value, str) and str(UUID(value)) == value and UUID(value).int
        )
    for key in ("tree", "baseline", "recipe"):
        require(re.fullmatch("[a-f0-9]{64}", grant[key]))
    require(re.fullmatch("sha256:[a-f0-9]{64}", grant["image"]))
    window.validate_editable(grant["editable"])
    paths = ",".join("'" + path + "'" for path in grant["editable"])
    count = grant["maxSubmissions"]
    require(type(count) is int and count in (1, 2))
    expires = grant["expiresAt"]
    require(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z", expires))
    deadline = datetime.strptime(expires, "%Y-%m-%dT%H:%M:%S.%fZ").replace(
        tzinfo=timezone.utc
    )
    # The provider deadline is unchanged. Keep SQL access for drain/receipts.
    until = (
        (deadline + timedelta(hours=1))
        .isoformat(timespec="milliseconds")
        .replace("+00:00", "Z")
    )
    org, owner, project = grant["org"], grant["owner"], grant["project"]
    target, owner_check, policy = window.guards(data, org, owner)
    # open.sql takes the same lock before checking whether this worker can
    # be reused. Closed offers are retained. Neither path can adopt a role.
    guard = (
        target
        + policy
        + f"""
SET LOCAL idle_in_transaction_session_timeout = '90s';
LOCK TABLE b4beta.offer IN SHARE ROW EXCLUSIVE MODE;
DO $grant$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM b4beta.offer o JOIN pg_roles r ON r.oid = o.worker_oid
        WHERE r.rolname = 'b4preview_worker' AND o.grant_id = '{grant["id"]}'
          AND o.org_id = '{org}' AND o.owner_id = '{owner}' AND o.terms = '{window.PROJECT}'
          AND o.approved_project_id = '{project}' AND o.workspace = '{grant["workspace"]}'
          AND o.tree_sha256 = '{grant["tree"]}' AND o.stage_sha256 = '{grant["baseline"]}'
          AND o.recipe_sha256 = '{grant["recipe"]}' AND o.image = '{grant["image"]}'
          AND o.editable = ARRAY[{paths}] AND o.max_submissions = {count}
          AND o.expires_at = '{expires}'
    ) OR EXISTS (SELECT 1 FROM b4beta.offer WHERE grant_id <> '{grant["id"]}')
    THEN RAISE EXCEPTION 'Expected only the original single trial and worker'; END IF;
END;
$grant$;
"""
    )
    scope = f"org_id = '{org}' AND owner_id = '{owner}' AND project_id = '{project}'"
    # Direct queries use the worker's policies. Security-barrier views use
    # their owner's policies, but the session is still the worker. Limit both.
    limits = "".join(
        f"""
CREATE POLICY single_trial ON b4projects.{table} AS RESTRICTIVE TO b4preview_worker
    USING ({scope});
"""
        for table in ("projects", "jobs", "revisions")
    )
    limits += f"""
CREATE POLICY trial_view ON b4projects.jobs AS RESTRICTIVE TO b4hub_owner
    USING (session_user <> 'b4preview_worker' OR ({scope}));
CREATE POLICY trial_view ON b4beta.offer AS RESTRICTIVE TO b4hub_owner
    USING (session_user <> 'b4preview_worker' OR grant_id = '{grant["id"]}');
"""
    login = (
        guard
        + owner_check
        + f"""
DO $login$
BEGIN
{window.WORKER_CHECK}
{check_access()}
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles r WHERE r.rolname='b4preview_worker'
          AND NOT r.rolcanlogin AND r.rolvaliduntil IS NULL AND r.rolconnlimit=-1
          AND NOT EXISTS (SELECT 1 FROM pg_stat_activity WHERE usesysid=r.oid)
          AND NOT EXISTS (SELECT 1 FROM pg_auth_members WHERE roleid=r.oid AND member <> current_user::regrole)
          AND has_schema_privilege(r.oid, 'b4beta', 'USAGE')
          AND has_schema_privilege(r.oid, 'b4projects', 'USAGE')
          AND NOT has_database_privilege(r.oid, current_database(), 'CREATE')
          AND NOT EXISTS (SELECT 1 FROM pg_namespace WHERE nspname IN ('public','b4projects','b4beta')
                          AND has_schema_privilege(r.oid, oid, 'CREATE'))
    ) OR NOT EXISTS (
        SELECT 1 FROM b4beta.offer WHERE NOT closed AND expires_at > clock_timestamp()
          AND expires_at <= clock_timestamp() + interval '45 minutes'
    ) THEN RAISE EXCEPTION 'Expected an unused worker and open offer'; END IF;
    IF (SELECT count(*) FROM pg_class
        WHERE oid IN ('b4projects.jobs'::regclass,'b4projects.projects'::regclass,
                      'b4projects.revisions'::regclass)
          AND pg_get_userbyid(relowner)=current_user AND relrowsecurity AND relforcerowsecurity) <> 3
       OR (SELECT count(*) FROM pg_class
           WHERE oid IN ('b4beta.binding'::regclass,'b4projects.authorized_jobs'::regclass)
             AND pg_get_userbyid(relowner)=current_user AND relkind='v'
             AND 'security_barrier=true'=ANY(reloptions)) <> 2
    THEN RAISE EXCEPTION 'Expected forced project isolation'; END IF;
END;
$login$;
SET LOCAL password_encryption = 'scram-sha-256';
\\password b4preview_worker
{limits}
DO $deadline$
BEGIN
    IF clock_timestamp() >= '{expires}'::timestamptz
    THEN RAISE EXCEPTION 'Trial expired during login preparation'; END IF;
END;
$deadline$;
ALTER ROLE b4preview_worker LOGIN CONNECTION LIMIT 3 VALID UNTIL '{until}';
COMMIT;
"""
    )
    closed = (
        guard
        + f"""
-- Match withLedger's project and initial binding locks. Check outstanding
-- receipts in a new statement after taking both locks, with a fresh snapshot.
DO $drain$
BEGIN
    IF current_setting('transaction_isolation') <> 'read committed'
       OR NOT pg_try_advisory_xact_lock(hashtextextended('{org}/{owner}/{project}',0))
       OR NOT pg_try_advisory_xact_lock(hashtextextended('{org}/{owner}/{grant["id"]}',0))
    THEN RAISE EXCEPTION 'Require read committed and an idle worker'; END IF;
END;
$drain$;
DO $closed$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM b4beta.offer WHERE closed)
    THEN RAISE EXCEPTION 'Close the original trial first'; END IF;
    IF EXISTS (SELECT 1 FROM b4projects.jobs WHERE {scope}
               AND b4projects.pending(state,receipt))
    THEN RAISE EXCEPTION 'Reconcile outstanding deployment receipts first'; END IF;
END;
$closed$;
"""
    )
    revoke = (
        closed
        + """
ALTER ROLE b4preview_worker NOLOGIN PASSWORD NULL CONNECTION LIMIT 0 VALID UNTIL '-infinity';
REVOKE ALL ON b4beta.binding, b4projects.authorized_jobs, b4projects.revisions,
    b4projects.jobs, b4projects.projects FROM b4preview_worker;
REVOKE USAGE ON SCHEMA b4beta, b4projects FROM b4preview_worker;
COMMIT;
"""
    )
    # Credential expiry and NOLOGIN do not terminate existing sessions.
    # Check independently after commit. Never roll back a successful revoke.
    verify = (
        closed
        + f"""
DO $verify$
BEGIN
{check_access(revoked=True)}
    IF EXISTS (SELECT 1 FROM pg_roles r WHERE r.rolname='b4preview_worker'
               AND (r.rolcanlogin OR r.rolconnlimit <> 0
                    OR r.rolvaliduntil IS DISTINCT FROM '-infinity'::timestamptz
                    OR has_schema_privilege(r.oid, 'b4projects', 'USAGE')
                    OR has_schema_privilege(r.oid, 'b4beta', 'USAGE')
                    OR EXISTS (SELECT 1 FROM pg_stat_activity WHERE usesysid=r.oid)))
    THEN RAISE EXCEPTION 'Worker access or a session remains'; END IF;
END;
$verify$;
COMMIT;
"""
    )
    return {
        "operator.json": json.dumps(task, indent=2) + "\n",
        "login.sql": login,
        "revoke.sql": revoke,
        "verify.sql": verify,
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    actions = parser.add_subparsers(dest="action", required=True)
    for name in ("prepare", "access"):
        command = actions.add_parser(name, allow_abbrev=False)
        command.add_argument("prefix")
        command.add_argument("inventory", type=Path)
        command.add_argument("image", help="Reviewed shared-web ECR digest URI")
        if name == "prepare":
            command.add_argument("org")
            command.add_argument("owner")
        else:
            command.add_argument("grant", type=Path)
        command.add_argument(
            "out",
            type=Path,
            help="New absolute directory under a private review directory",
        )
    args = parser.parse_args(argv)
    try:
        inputs = (args.prefix, window.read_json(args.inventory), args.image)
        if args.action == "prepare":
            files = prepare(*inputs, args.org, args.owner)
        else:
            files = render(*inputs, window.read_json(args.grant))
        private(args.out.parent)
        args.out.mkdir(mode=0o700)
        for name, body in files.items():
            fd = os.open(args.out / name, os.O_WRONLY | os.O_EXCL | os.O_CREAT, 0o600)
            with os.fdopen(fd, "w") as handle:
                handle.write(body)
    except (KeyError, OSError, TypeError, ValueError, OverflowError):
        print(
            "Review the beta inventory, digest, trial inputs and private output path.",
            file=sys.stderr,
        )
        return 1
    print("Prepared disabled operator and SQL. No connections made.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
