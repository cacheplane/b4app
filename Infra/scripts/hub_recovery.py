#!/usr/bin/env python3
"""Read-only release check for a scheduled Hub backup and the live RDS restore window."""

import argparse
import sys
from datetime import date, datetime, time, timedelta, timezone

REGION = "us-east-2"
WEST = "us-west-2"
UTC = timezone.utc


class Hold(Exception):
    """A release condition has not been established."""


def require(condition, reason):
    if not condition:
        raise Hold(reason)


def only(items, description):
    rows = list(items)
    require(len(rows) == 1, f"expected one {description}, found {len(rows)}")
    return rows[0]


def scheduled(jobs, database, vault, plan_id, rule_id, start):
    return only(
        (
            job
            for job in jobs
            if job["CreationDate"].astimezone(UTC).date() == start.date()
            and job["State"] == "COMPLETED"
            and job["ResourceArn"] == database
            and job["BackupVaultName"] == vault
            and job.get("CreatedBy", {}).get("BackupPlanId") == plan_id
            and job.get("CreatedBy", {}).get("BackupRuleId") == rule_id
        ),
        "completed backup from the selected plan and daily rule on that UTC date",
    )


def copied(jobs, source, destination):
    return only(
        (
            job["DestinationRecoveryPointArn"]
            for job in jobs
            if job["State"] == "COMPLETED"
            and job["DestinationBackupVaultArn"] == destination
            and job["SourceRecoveryPointArn"] == source["RecoveryPointArn"]
            and job.get("CreatedByBackupJobId") == source["BackupJobId"]
        ),
        "completed cross-region copy of the selected backup",
    )


def check_point(point, snapshot, vault, name, database, expected, source_id):
    # Regional copies link to the original via the copy job. Only the
    # original snapshot reliably carries the source instance resource ID.
    if source_id is not None:
        require(snapshot["DbiResourceId"] == source_id, "snapshot from a replaced database")
    require(
        point["Status"] == "COMPLETED"
        and point["ResourceArn"] == database
        and point["BackupVaultArn"] == vault["BackupVaultArn"]
        and point["RecoveryPointArn"] == snapshot["DBSnapshotArn"] == expected
        and point.get("Lifecycle") == {"DeleteAfterDays": 35},
        "recovery point identity, status or retention mismatch",
    )
    require(
        snapshot["DBInstanceIdentifier"] == name
        and snapshot["Status"] == "available"
        and snapshot["Encrypted"]
        and point["IsEncrypted"]
        and point["EncryptionKeyArn"] == snapshot["KmsKeyId"] == vault["EncryptionKeyArn"],
        "snapshot unavailable or encryption mismatch",
    )


def check_window(first, last, now):
    require(
        first and last and first < last <= now and now - last <= timedelta(minutes=15),
        "empty restore window or latest time outside the 15-minute release check",
    )


def pages(client, operation, key, **params):
    for page in client.get_paginator(operation).paginate(**params):
        yield from page[key]


def verify(session, environment, day):
    name = f"b4hub-{environment}"
    prod = environment == "prod"
    now = datetime.now(UTC)
    start = datetime.combine(day, time.min, UTC)
    backup = session.client("backup")
    rds = session.client("rds")
    db = only(rds.describe_db_instances(DBInstanceIdentifier=name)["DBInstances"], "database")
    arn = db["DBInstanceArn"]
    require(
        db["DBInstanceIdentifier"] == name
        and db["StorageEncrypted"]
        and not db["PubliclyAccessible"]
        and db["DBInstanceStatus"] == "available",
        "database unavailable or unsafe",
    )

    plan_id = only(
        (
            p["BackupPlanId"]
            for p in pages(backup, "list_backup_plans", "BackupPlansList")
            if p["BackupPlanName"] == name
        ),
        "Hub backup plan",
    )
    rule = only(backup.get_backup_plan(BackupPlanId=plan_id)["BackupPlan"]["Rules"], "backup rule")
    require(
        rule["ScheduleExpression"] == "cron(0 6 * * ? *)"
        and rule.get("ScheduleExpressionTimezone", "Etc/UTC") in ("Etc/UTC", "UTC")
        and rule["TargetBackupVaultName"] == name
        and rule["Lifecycle"]["DeleteAfterDays"] == 35,
        "unexpected daily backup policy",
    )
    selection = only(
        pages(backup, "list_backup_selections", "BackupSelectionsList", BackupPlanId=plan_id),
        "database selection",
    )
    assignment = backup.get_backup_selection(
        BackupPlanId=plan_id, SelectionId=selection["SelectionId"]
    )["BackupSelection"]
    account = arn.split(":")[4]
    require(
        assignment["Resources"] == [arn]
        and not assignment.get("NotResources")
        and not assignment.get("ListOfTags")
        and not any(assignment.get("Conditions", {}).values())
        and assignment["IamRoleArn"] == f"arn:aws:iam::{account}:role/{name}-backup",
        "unexpected database assignment or backup role",
    )

    jobs = pages(
        backup,
        "list_backup_jobs",
        "BackupJobs",
        ByResourceArn=arn,
        ByCreatedAfter=start,
        ByCreatedBefore=start + timedelta(days=1),
    )
    job = scheduled(jobs, arn, name, plan_id, rule["RuleId"], start)
    require(
        timedelta(0) <= now - job["CreationDate"] < timedelta(hours=36),
        "scheduled point is stale or future-dated",
    )

    def verify_point(region, vault, point_arn):
        point = session.client("backup", region_name=region).describe_recovery_point(
            BackupVaultName=vault["BackupVaultName"], RecoveryPointArn=point_arn
        )
        snapshot = only(
            session.client("rds", region_name=region).describe_db_snapshots(
                DBSnapshotIdentifier=point_arn
            )["DBSnapshots"],
            "snapshot",
        )
        check_point(
            point,
            snapshot,
            vault,
            name,
            arn,
            point_arn,
            db["DbiResourceId"] if region == REGION else None,
        )
        print(
            region,
            "encrypted and available, expires",
            point["CalculatedLifecycle"]["DeleteAt"].astimezone(UTC),
        )

    source = backup.describe_backup_vault(BackupVaultName=name)
    require(source["EncryptionKeyArn"] == db["KmsKeyId"], "source vault key mismatch")
    verify_point(REGION, source, job["RecoveryPointArn"])
    print("Scheduled backup completed", job["CompletionDate"].astimezone(UTC))
    if prod:
        west = session.client("backup", region_name=WEST).describe_backup_vault(
            BackupVaultName=name + "-copy"
        )
        action = only(rule["CopyActions"], "copy policy")
        require(
            action["DestinationBackupVaultArn"] == west["BackupVaultArn"]
            and action["Lifecycle"]["DeleteAfterDays"] == 35,
            "unexpected copy policy",
        )
        copies = pages(backup, "list_copy_jobs", "CopyJobs", ByResourceArn=arn, ByCreatedAfter=start)
        verify_point(WEST, west, copied(copies, job, west["BackupVaultArn"]))
    else:
        require(not rule.get("CopyActions"), "unexpected test copy policy")

    retention = 14 if prod else 7
    require(
        db["BackupRetentionPeriod"] == retention and not db["PendingModifiedValues"],
        "wrong live retention or pending database changes",
    )
    automatic = only(
        rds.describe_db_instance_automated_backups(DbiResourceId=db["DbiResourceId"])[
            "DBInstanceAutomatedBackups"
        ],
        "automatic backup",
    )
    require(
        automatic["Status"] == "active"
        and automatic["DBInstanceArn"] == arn
        and automatic["BackupRetentionPeriod"] == retention
        and automatic["Encrypted"]
        and automatic["KmsKeyId"] == db["KmsKeyId"],
        "automatic backup mismatch",
    )
    window = automatic["RestoreWindow"]
    first, last = window.get("EarliestTime"), window.get("LatestTime")
    check_window(first, last, datetime.now(UTC))
    print(
        "RDS retention",
        retention,
        "days. Restore window",
        first.astimezone(UTC),
        "to",
        last.astimezone(UTC),
    )


def main():
    import boto3
    import botocore.exceptions as errors

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("environment", choices=("test", "prod"))
    parser.add_argument("day", type=date.fromisoformat, help="scheduled run date in UTC (YYYY-MM-DD)")
    args = parser.parse_args()
    try:
        session = boto3.Session(profile_name="b4hub-" + args.environment, region_name=REGION)
        verify(session, args.environment, args.day)
    except Hold as exc:
        sys.exit(f"HOLD — {exc}")
    except (errors.BotoCoreError, errors.ClientError, KeyError, ValueError) as exc:
        sys.exit(f"HOLD — could not confirm recovery metadata ({type(exc).__name__})")


if __name__ == "__main__":
    main()
