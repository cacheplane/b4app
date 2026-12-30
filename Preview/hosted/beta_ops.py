"""Read-only checks for the test Hub or one already-provisioned disposable beta."""

import argparse
import contextlib
from datetime import datetime, timedelta, timezone
import http.client
import io
import json
from pathlib import Path
import sys
import time

import beta_backup
import pilot
from stack import ACCOUNT, REGION, require

sys.path.insert(0, str(pilot.ROOT))
from Infra.scripts import hub_recovery  # noqa: E402


class TestSession:
    """Reuse the repository backup verifier with the test operator's guarded clients."""

    def __init__(self, svc):
        self.svc = svc

    def client(self, name, region_name=REGION):
        require(name in ("backup", "rds") and region_name == REGION)
        client = self.svc(name)
        require(client.meta.region_name == REGION)
        return client


@contextlib.contextmanager
def check_alert(alerts, code, action):
    # Report every independent failure. Never log AWS payloads or private records.
    try:
        yield
    except Exception:
        alerts[code] = action


def hub(svc, now, alerts):
    with check_alert(
        alerts,
        "service",
        "Check the test ECS deployment and running tasks. Hold invitations.",
    ):
        ecs = svc("ecs")
        require(ecs.meta.region_name == REGION)
        reply = ecs.describe_services(cluster=pilot.HUB, services=[pilot.HUB + "-hub"])
        require(not reply["failures"])
        (service,) = reply["services"]
        require(
            service["clusterArn"]
            == f"arn:aws:ecs:{REGION}:{ACCOUNT}:cluster/{pilot.HUB}"
            and service["serviceName"] == pilot.HUB + "-hub"
            and service["status"] == "ACTIVE"
            and service["runningCount"] == service["desiredCount"] > 0
            and service["pendingCount"] == 0
        )
    with check_alert(
        alerts,
        "readiness",
        "Check the test Hub /readyz, maintenance and migration status.",
    ):
        with contextlib.closing(
            http.client.HTTPSConnection("hub.test.b4.run", timeout=10)
        ) as conn:
            conn.request("GET", "/readyz")
            reply = conn.getresponse()
            require(reply.status == 200)
            data = json.loads(reply.read(4096))
            require(
                data["ok"] is True
                and data["migrations"] == "current"
                and data["relay"] == data["instances"] == "ok"
                and data.get("maintenance") is None
            )

    # At 18:00 UTC yesterday's 06:00 backup reaches the release gate's 36-hour
    # limit. Require today's scheduled point from then on. An ad hoc job cannot fill it.
    day = (now - timedelta(hours=18)).date()
    with check_alert(
        alerts,
        "hubBackup",
        f"Check the {day} test AWS Backup job, encrypted 35-day vault point and 7-day RDS restore window. See Infra runbook 8.",
    ):
        with contextlib.redirect_stdout(io.StringIO()):
            hub_recovery.verify(TestSession(svc), "test", day)
    return {"scheduledDay": day.isoformat()}


def provider_cleanup(folder, now, *, window):
    pilot.private(folder)
    pending = (folder / "provider-pending").exists()
    if (folder / "drained").exists():
        proof = beta_backup._record(folder / "drained")
        require(
            not pending
            and proof["state"] == "drained"
            and proof["outstandingServers"] == proof["unconfirmed"] == 0
        )
        if window:
            grant = beta_backup._record(folder / "grant.json")
            ledger = beta_backup._record(folder / "receipts.json")
            require(
                ledger["grant"] == grant["id"]
                and ledger["workspace"] == grant["workspace"]
            )
            require(all(row["state"] == "removed" for row in ledger["receipts"]))
        return
    if not window and not pending:
        require(not (folder / "grant.json").exists())
        return
    grant = beta_backup._record(folder / "grant.json")
    require(now < datetime.fromisoformat(grant["expiresAt"]))
    if (folder / "receipts.json").exists():
        ledger = beta_backup._record(folder / "receipts.json")
        require(ledger["grant"] == grant["id"])
        if window:
            require(ledger["workspace"] == grant["workspace"])
        for row in ledger["receipts"]:
            if row["state"] != "removed":
                require(now < datetime.fromisoformat(row["retireAt"]))


def trial(svc, now, alerts, folder, max_age):
    pilot.private(folder)
    state = beta_backup._record(folder / "state")
    pilot.identity(state)
    started = state["started"]
    epoch = int(now.timestamp())
    require(type(started) is int and 0 < started <= epoch)
    elapsed = epoch - started
    with check_alert(
        alerts,
        "stack",
        "Confirm the exact test stack and mode. After teardown run audit.py.",
    ):
        desc = pilot.inspect_stack(svc, state)
        require(
            desc["StackStatus"] == "CREATE_COMPLETE"
            and any(
                tag["Key"] == "Mode" and tag["Value"] == "self-service-v1"
                for tag in desc["Tags"]
            )
        )
    if elapsed >= 120 * 60:
        alerts["teardown"] = (
            "Trial window closed. Reconcile the provider, then destroy and audit the original stack."
        )
    if "stack" in alerts:
        return {}
    result = {"elapsedSeconds": elapsed}
    if not (folder / "backup.json").exists():
        if elapsed >= max_age * 60:
            alerts["backupDue"] = (
                "No verified backup. Run beta.py backup before the trial window closes."
            )
        return result
    with check_alert(
        alerts,
        "vault",
        "Check receipt permissions and the pinned private vault version. Keep all prior pins.",
    ):
        pin = beta_backup._record(folder / "backup.json")
        beta_backup.check_pin(state["name"], pin)
        require(type(pin["captured"]) is int and started <= pin["captured"] <= epoch)
        s3 = svc("s3")
        target = beta_backup._bucket(s3, state["name"], "vault")
        item = s3.head_object(**target, Key=pin["key"], VersionId=pin["version"])
        require(
            item["VersionId"] == pin["version"]
            and item["ContentLength"] == pin["size"]
            and item["ServerSideEncryption"] == "AES256"
        )
        result["backupAgeSeconds"] = epoch - pin["captured"]
        if result["backupAgeSeconds"] >= max_age * 60:
            alerts["backupDue"] = (
                "Stale backup. Take a new backup and repeat the pinned restore."
            )
        with check_alert(
            alerts,
            "restoreDue",
            "Run beta_backup.py restore against the latest receipt. Confirm verified source and local cleanup.",
        ):
            proof = beta_backup._record(folder / "recovery.json")
            require(
                proof["sha256"] == pin["sha256"]
                and pin["captured"] <= proof["finished"] <= epoch
                and proof["objects"] == pin["objects"] > 0
                and proof["tables"] > 0
            )
    return result


def check(mode, now, folder=None, max_age=None):
    alerts = {}
    result = dict(mode=mode, checkedAt=now.isoformat(), alerts=alerts)
    # Expiry and cleanup evidence must still alert if the AWS session has expired.
    if folder is not None:
        with check_alert(
            alerts,
            "cleanup",
            "Pause and drain the worker. Confirm empty provider inventory and key removal. Preserve the original records.",
        ):
            provider_cleanup(folder, now, window=mode == "hub")
    with check_alert(
        alerts,
        "inventory",
        "Check the test account session, read permissions and private run records. Monitoring is unconfirmed.",
    ):
        svc = pilot.session()
        if mode == "hub":
            result.update(hub(svc, now, alerts))
        else:
            require(mode == "trial" and 0 < max_age < 120)
            result.update(trial(svc, now, alerts, folder, max_age))
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="mode", required=True)
    hub_check = commands.add_parser("hub", help="existing test Hub")
    hub_check.add_argument(
        "--window",
        dest="directory",
        type=Path,
        help="private grant and worker receipt directory",
    )
    trial_check = commands.add_parser("trial", help="one attended self-service run")
    trial_check.add_argument("directory", type=Path)
    trial_check.add_argument("--max-age-minutes", required=True, type=int)
    for command in (hub_check, trial_check):
        command.add_argument(
            "--watch", action="store_true", help="repeat until interrupted"
        )
    args = parser.parse_args(argv)
    if args.mode == "trial" and not 0 < args.max_age_minutes < 120:
        parser.error(
            "Choose a backup interval shorter than the 120-minute trial window"
        )
    while True:
        report = check(
            args.mode,
            datetime.now(timezone.utc),
            args.directory,
            getattr(args, "max_age_minutes", None),
        )
        print(json.dumps(report), flush=True)
        if report["alerts"] and sys.stderr.isatty():
            print(
                "\aBeta alert. Review the actions above.", file=sys.stderr, flush=True
            )
        if not args.watch:
            return int(bool(report["alerts"]))
        time.sleep(60 if args.directory else 900)


if __name__ == "__main__":
    sys.exit(main())
