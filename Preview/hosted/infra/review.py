"""Offline review of one proposed, additions-only shared-beta change set."""

import argparse
import json
import re
from pathlib import Path
import sys
from uuid import UUID

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from infra import integration, operator_access, storage, worker
from stack import ACCOUNT, PREFIX, REGION, require
from window import read_json

KINDS = ("storage", "projects", "worker", "operator")


def estimate():
    # Ohio ARM rates in millionths of a dollar per hour. Four service hours
    # plus four 15-minute operator tasks. Both include a public IPv4 address.
    task = 32_380 // 4 + 3_560 // 2 + 5_000
    disk = (20 * 80_000 + 729) // 730
    host = 33_600 + 5_000 + disk
    aws = 5 * task + (7 * host + 1) // 2
    # Two Small Serverless leases at 30 minutes each. The worker reserves
    # more per attempt. These are alternative estimates of the same work.
    provider = 72_000
    return dict(
        modeledCents=(aws + provider + 9999) // 10000,
        reservationCents=30,
        stopNewWorkCents=100,
        trialCents=200,
    )


def expected(kind, prefix, data, image, org, owner, public):
    require(kind in KINDS and re.fullmatch(PREFIX, prefix))
    integration.verify(data)
    if kind == "storage":
        return storage.template(prefix)
    if kind == "projects":
        return integration.template(prefix, data, image, org, owner)
    if kind == "operator":
        return operator_access.template(prefix, data, image)
    return worker.template(prefix, data, public)


def match_template(expected_body, actual):
    # Compare the original JSON from GetTemplate, not just the action list.
    # Canonical JSON keeps booleans distinct from numbers.
    require(
        json.dumps(expected_body, sort_keys=True) == json.dumps(actual, sort_keys=True)
    )


def pending(change, export):
    # An update of a disabled stack could also have additions only. Require
    # the shell of a new stack, named by immutable ID in DescribeStacks.
    require(not export.get("NextToken") and len(export["Stacks"]) == 1)
    row = export["Stacks"][0]
    require(
        row["StackName"] == change["StackName"]
        and row["StackId"] == change["StackId"]
        and row.get("ChangeSetId", change["ChangeSetId"]) == change["ChangeSetId"]
        and row["StackStatus"] == "REVIEW_IN_PROGRESS"
    )
    require(
        not any(
            row.get(key)
            for key in (
                "RoleARN",
                "NotificationARNs",
                "ParentId",
                "RootId",
                "Tags",
                "EnableTerminationProtection",
            )
        )
    )


def review(prefix, kind, body, change, change_set_id):
    require(kind in KINDS and re.fullmatch(PREFIX, prefix))
    name = prefix + "-" + kind
    require(change["StackName"] == name and change["ChangeSetId"] == change_set_id)
    require(change["ChangeSetName"] == name)
    required = ["CAPABILITY_NAMED_IAM"] if kind in ("storage", "operator") else []
    require(change.get("Capabilities", []) == required)
    # These side effects and alternate identities are not in the template.
    require(
        not any(
            change.get(k)
            for k in (
                "RoleARN",
                "Tags",
                "RootChangeSetId",
                "NotificationARNs",
                "ImportExistingResources",
                "ResourcesToImport",
                "DeploymentMode",
                "OnStackFailure",
            )
        )
    )
    rollback = change.get("RollbackConfiguration", {})
    require(not rollback.get("RollbackTriggers"))
    require(rollback.get("MonitoringTimeInMinutes", 0) == 0)
    arn = f"arn:aws:cloudformation:{REGION}:{ACCOUNT}:"
    for key, base in (
        ("StackId", "stack/" + name),
        ("ChangeSetId", "changeSet/" + name),
    ):
        value = change[key]
        suffix = value.removeprefix(arn + base + "/")
        require(suffix != value and str(UUID(suffix)) == suffix)
    require(
        change["Status"] == "CREATE_COMPLETE"
        and change["ExecutionStatus"] == "AVAILABLE"
    )
    require(not change.get("NextToken") and not change.get("IncludeNestedStacks"))
    require(not change.get("NestedStackId") and not change.get("ParentChangeSetId"))
    params = set(body["Parameters"])
    for item in change["Parameters"]:
        key = item["ParameterKey"]
        require(key in params and not item.get("UsePreviousValue"))
        params.remove(key)
        if key == "Image":
            require(
                item["ParameterValue"] == worker.AL2023
                and re.fullmatch("ami-[0-9a-f]{17}", item["ResolvedValue"])
            )
        else:
            require(item["ParameterValue"] == "enabled" and "ResolvedValue" not in item)
    require(not params)
    unseen = set(body["Resources"])
    for item in change["Changes"]:
        require(item["Type"] == "Resource")
        resource = item["ResourceChange"]
        key = resource["LogicalResourceId"]
        require(
            key in unseen and resource["ResourceType"] == body["Resources"][key]["Type"]
        )
        require(
            resource["Action"] == "Add"
            and resource.get("Replacement", "False") == "False"
        )
        require(
            not resource.get("PhysicalResourceId") and not resource.get("ChangeSetId")
        )
        unseen.remove(key)
    require(not unseen)
    return len(change["Changes"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kind", choices=KINDS)
    parser.add_argument("prefix")
    parser.add_argument("inventory", type=Path)
    parser.add_argument(
        "original",
        type=Path,
        help="Original template body JSON for this exact change set",
    )
    parser.add_argument("change", type=Path, help="Complete DescribeChangeSet JSON")
    parser.add_argument(
        "--stack", type=Path, required=True, help="DescribeStacks JSON for this StackId"
    )
    parser.add_argument(
        "--change-set-id",
        required=True,
        help="Full immutable ARN used to collect both original and change",
    )
    parser.add_argument("--image")
    parser.add_argument("--org")
    parser.add_argument("--owner")
    parser.add_argument("--public-key", type=Path)
    args = parser.parse_args()
    try:
        public = args.public_key.read_text().strip() if args.public_key else None
        body = expected(
            args.kind,
            args.prefix,
            read_json(args.inventory),
            args.image,
            args.org,
            args.owner,
            public,
        )
        match_template(body, read_json(args.original))
        change = read_json(args.change)
        pending(change, read_json(args.stack))
        count = review(args.prefix, args.kind, body, change, args.change_set_id)
        print(
            json.dumps(
                dict(
                    scope=args.kind,
                    additions=count,
                    estimate=estimate(),
                    result="Offline comparison only. No changes applied.",
                )
            )
        )
    except (AttributeError, KeyError, OSError, TypeError, ValueError, RecursionError):
        parser.exit(
            1,
            "Review refused. Check the test target, original template and complete change set.\n",
        )


if __name__ == "__main__":
    main()
