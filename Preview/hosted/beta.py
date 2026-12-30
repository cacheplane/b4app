#!/usr/bin/env python3
"""Operator-only rehearsal. One disposable account, project and private preview."""

import base64
import contextlib
import datetime
import hashlib
import secrets
import socket
import uuid
from concurrent.futures import ThreadPoolExecutor

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

import beta_stack
import pilot
from stack import require, ACCOUNT, REGION

MODE = "self-service-v1"
ACTIONS = (
    "up",
    "status",
    "connect",
    "destroy",
    "stage",
    "setup",
    "enroll",
    "invite",
    "bind",
    "worker",
    "pause",
    "inspect",
    "drain",
    "backup",
    "receipts",
    "restart",
    "activate",
    "resume",
)


def outputs(desc, state):
    require(any(t["Key"] == "Mode" and t["Value"] == MODE for t in desc["Tags"]))
    values = {o["OutputKey"]: o["OutputValue"] for o in desc["Outputs"]}
    for key in ["Instance", "Worker"]:
        require(re.fullmatch(r"i-[a-f0-9]{17}", values[key]))
    require(values["Worker"] != values["Instance"])
    require(
        re.fullmatch(
            r"https://[a-z0-9]{10}\.execute-api\.us-east-2\.amazonaws\.com",
            values["Endpoint"],
        )
    )
    require(
        re.fullmatch(
            re.escape(state["name"]) + r"\.[a-z0-9]+\.us-east-2\.rds\.amazonaws\.com",
            values["Database"],
        )
    )
    require(
        values["RootSecret"].startswith(
            f"arn:aws:secretsmanager:{REGION}:{ACCOUNT}:secret:rds!db-"
        )
    )
    return values


def run(folder, action):
    os.umask(0o077)
    pilot.private(folder)
    svc = pilot.session()
    if action == "up":
        return pilot.prepare(svc, folder, render=beta_stack.template, mode=MODE)
    state = json.loads((folder / "state").read_text())
    desc = pilot.inspect_stack(svc, state)
    require(any(t["Key"] == "Mode" and t["Value"] == MODE for t in desc["Tags"]))
    elapsed = time.time() - state["started"]
    if action == "status":
        print(desc["StackStatus"], "elapsed minutes", round(elapsed / 60, 1))
        return
    if action == "destroy" and desc["StackStatus"] in (
        "DELETE_IN_PROGRESS",
        "DELETE_COMPLETE",
    ):
        pilot.finish(svc, state, folder)
        return erase(folder)
    require(desc["StackStatus"] == "CREATE_COMPLETE")
    if action == "destroy":
        pilot.stop(svc, state, folder)
        return erase(folder)
    if action not in ("inspect", "drain", "receipts", "pause"):
        require(0 <= elapsed < 120 * 60, "Insufficient cleanup window")
    info = outputs(desc, state)
    if action == "connect":
        pilot.connect(svc, info["Instance"], folder)
        pinned = (folder / "hosts").read_text()
        pilot.connect(svc, info["Worker"], folder)
        with (folder / "hosts").open("a") as f:
            f.write(pinned)
        (folder / "origin").write_text(info["Endpoint"])
        print("Pinned both host keys and saved the dedicated HTTPS origin")
        return
    require((folder / "origin").read_text() == info["Endpoint"])
    if (folder / "binding").exists():
        project = (folder / "binding").read_text()
        require(str(uuid.UUID(project)) == project)
        state = {**state, "project": project}
    return operate(svc, folder, state, info, action)


def erase(folder):
    for name in [
        "invitation",
        "writer",
        "reader",
        "clients.json",
        "credentials",
        "grant.json",
    ]:
        (folder / name).unlink(missing_ok=True)


HERE = Path(__file__).resolve().parent
TLS = "?sslmode=verify-full&sslrootcert=/run/b4beta/ca.pem"


def send(remote, name, raw):
    require(re.fullmatch("[a-z.]+", name))
    target = "/run/b4beta/" + name
    subprocess.run(
        remote
        + [f"sudo sh -c 'umask 077; cat >{target}.new && mv -f {target}.new {target}'"],
        input=raw,
        check=True,
    )


def stage(svc, folder, state, web, worker):
    images = pilot.private(folder.parent / "images")
    ids = (images / "images").read_text().strip()
    require(re.fullmatch(r"sha256:[0-9a-f]{64} sha256:[0-9a-f]{64}", ids))
    archive = images / "runtime.tgz"
    with archive.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    bucket = state["name"] + "-stage"
    svc("s3").upload_file(
        str(archive),
        bucket,
        "runtime.tgz",
        ExtraArgs={"ExpectedBucketOwner": ACCOUNT, "ServerSideEncryption": "AES256"},
    )

    def load(remote):
        subprocess.run(
            remote + [f"sudo bash -s -- {bucket} {digest} {ids}"],
            input=(HERE / "beta-load.sh").read_bytes(),
            check=True,
        )
        send(remote, "ca.pem", (folder.parent / "ca.pem").read_bytes())

    with ThreadPoolExecutor(max_workers=2) as pool:
        list(pool.map(load, [web, worker]))
    (folder / "builder").write_text(ids.split()[1])
    print("Verified runtime and builder digests on both hosts")


@contextlib.contextmanager
def tunnel(web, host):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    cmd = web[:-1] + [
        "-N",
        "-o",
        "ExitOnForwardFailure=yes",
        "-L",
        f"127.0.0.1:{port}:{host}:5432",
        web[-1],
    ]
    with subprocess.Popen(cmd, stdin=subprocess.DEVNULL) as proc:
        try:
            for _ in range(90):
                require(proc.poll() is None)
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=1):
                        break
                except OSError:
                    time.sleep(0.5)
            else:
                raise TimeoutError("Database tunnel")
            yield str(port)
        finally:
            proc.terminate()


def pg(host, port, folder, user, password, database):
    return dict(
        PGHOST=host,
        PGHOSTADDR="127.0.0.1",
        PGPORT=port,
        PGUSER=user,
        PGPASSWORD=password,
        PGDATABASE=database,
        PGSSLMODE="verify-full",
        PGSSLROOTCERT=str(folder.parent / "ca.pem"),
    )


def sql(env, statement):
    # Do not expose connection strings, SQL or role passwords on the command line or in errors.
    p = subprocess.run(
        [Path(os.environ["B4_BETA_PG_BIN"]) / "psql", "-XqtA", "-v", "ON_ERROR_STOP=1"],
        env={"PATH": os.environ["PATH"], **env},
        input=statement.encode(),
        capture_output=True,
    )
    if p.returncode:
        reason = re.findall(rb"(?:ERROR|FATAL):\s+([a-zA-Z ]+)", p.stderr)
        raise RuntimeError(
            "PostgreSQL setup failed: "
            + (reason[0].decode()[:80] if reason else "check tunnel, CA and psql")
        )
    return p.stdout.decode().strip()


def admin(web, url, command, app=""):
    # Read admin URLs from stdin for the lifetime of a single migration or invite.
    shell = (
        "read -r DATABASE_ADMIN_URL; read -r DATABASE_URL; export DATABASE_ADMIN_URL DATABASE_URL; exec b4hub "
        + command
    )
    docker = (
        "sudo docker run --rm -i --network host --ulimit core=0:0 -v /run/b4beta/ca.pem:/run/b4beta/ca.pem:ro --entrypoint bash b4-preview:beta -ec '"
        + shell
        + "'"
    )
    return subprocess.check_output(
        web + [docker], input=f"{url}\n{app}\n".encode()
    ).decode()


def lines(values):
    require(all("\n" not in v and "\r" not in v for v in values.values()))
    return "".join(f"{k}={v}\n" for k, v in values.items()).encode()


def setup(svc, web, folder, info, state, config, owner, app):
    host = info["Database"]
    db = svc("rds").describe_db_instances(DBInstanceIdentifier=state["name"])[
        "DBInstances"
    ][0]
    require(
        db["Endpoint"]["Address"] == host
        and db["MasterUserSecret"]["SecretArn"] == info["RootSecret"]
    )
    root = json.loads(
        svc("secretsmanager").get_secret_value(SecretId=info["RootSecret"])[
            "SecretString"
        ]
    )
    require(root["username"] == "beta_admin")
    with tunnel(web, host) as port:
        master = pg(host, port, folder, "beta_admin", root["password"], "postgres")
        if not sql(master, "SELECT 1 FROM pg_roles WHERE rolname='b4hub_owner'"):
            sql(
                master,
                f"CREATE ROLE b4hub_owner WITH LOGIN CREATEROLE PASSWORD '{config['owner']}';",
            )
        sql(master, "GRANT b4hub_owner TO CURRENT_USER;")
        if not sql(master, "SELECT 1 FROM pg_database WHERE datname='b4preview'"):
            sql(master, "CREATE DATABASE b4preview OWNER b4hub_owner;")
        env = pg(host, port, folder, "b4hub_owner", config["owner"], "b4preview")
        admin(web, owner, "migrate", app)
        if not sql(env, "SELECT 1 FROM pg_namespace WHERE nspname='b4projects'"):
            sql(env, (HERE.parent / "hub/schema.sql").read_text())
        if not sql(env, "SELECT 1 FROM pg_roles WHERE rolname='b4preview_worker'"):
            sql(
                env,
                f"""BEGIN;
                CREATE ROLE b4preview_worker LOGIN PASSWORD '{config["worker"]}';
                GRANT USAGE ON SCHEMA b4projects TO b4preview_worker;
                GRANT SELECT ON b4projects.jobs,b4projects.authorized_jobs,b4projects.revisions TO b4preview_worker;
                GRANT SELECT(org_id,owner_id,project_id,generation,preview,preview_state),
                    UPDATE(preview_state) ON b4projects.projects TO b4preview_worker;
                GRANT UPDATE(state,receipt,updated_at) ON b4projects.jobs TO b4preview_worker;
                COMMIT;""",
            )
        require(
            sql(
                env,
                "SELECT NOT (rolsuper OR rolbypassrls OR rolcreaterole) FROM pg_roles WHERE rolname='b4preview_worker'",
            )
            == "t"
        )
    admin(web, owner, "protocol raise 2")
    result = admin(
        web,
        owner,
        "seed --org preview --org-name Preview --user tester --name Tester --email tester@preview.invalid",
    )
    ids = re.findall(r"\(([a-f0-9-]{36})\)", result)
    require(len(ids) == 2)
    (folder / "identity").write_text(json.dumps(ids))
    send(
        web,
        "web",
        lines(
            dict(
                DATABASE_URL=app,
                B4HUB_SECRET_KEY=base64.b64encode(
                    bytes.fromhex(config["secret"])
                ).decode(),
                B4HUB_PUBLIC_URL=info["Endpoint"],
                B4HUB_WEBAUTHN_RP_ID=info["Endpoint"][8:],
                B4HUB_PROJECT_STORAGE_TOKEN=config["store"],
                B4HUB_PROJECT_RESTORE_TOKEN=config["read"],
                B4_PREVIEW_BUCKET=state["name"] + "-data",
            )
        ),
    )
    subprocess.run(
        web
        + [
            "sudo docker run --name b4-beta-web --restart on-failure:5 --init -d --network host --ulimit core=0:0 --log-opt max-size=2m --log-opt max-file=2 -v /run/b4beta:/run/b4beta:ro --entrypoint bash b4-preview:beta hosted/beta-web.sh >/dev/null"
        ],
        check=True,
    )
    print(
        "Migrated the private database, provisioned roles and started the invitation service"
    )


def command(worker, action):
    raw = subprocess.check_output(
        worker + ["sudo bash -s -- " + action],
        input=(HERE / "beta-worker.sh").read_bytes(),
    )
    print(raw.decode().strip())
    return raw


def provider(folder, state, host, config, worker):
    workspace = (folder.parent / "workspace").read_text().strip()
    require(str(uuid.UUID(workspace)) == workspace and not sys.stdin.isatty())
    org, user = json.loads((folder / "identity").read_text())
    grant = dict(
        id=str(uuid.uuid4()),
        org=org,
        owner=user,
        project=state["project"],
        workspace=workspace,
        baseline=json.loads((HERE.parent / "example/package/report.json").read_text())[
            "stageSha256"
        ],
        image=(folder / "builder").read_text(),
        editable=["src/app/release-notes/index.ts"],
        expiresAt=(
            datetime.datetime.now(datetime.timezone.utc)
            + datetime.timedelta(minutes=45)
        ).isoformat(),
        maxSubmissions=1,
        maxActiveServers=1,
        paused=True,
        spend=dict(maxCents=15, submissionCents=5, hourlyCents=10, maxMinutes=30),
    )
    key = subprocess.check_output(
        ["node", HERE / "beta-inventory.mjs", "pipe", workspace]
    )
    pending = folder / "provider-pending"
    require(not pending.exists() and not (folder / "drained").exists())
    (folder / "grant.json").write_text(json.dumps(grant))
    send(
        worker,
        "env",
        lines(
            dict(
                B4_PREVIEW_SUPERVISOR="private-b4run-us",
                B4_HOSTED_ACCOUNT_ID=ACCOUNT,
                B4_HOSTED_WORKSPACE=workspace,
                B4_PREVIEW_BUCKET=state["name"] + "-data",
                AWS_REGION=REGION,
                B4_PREVIEW_DATABASE_URL=f"postgres://b4preview_worker:{config['worker']}@{host}:5432/b4preview?sslmode=verify-full",
                B4_PREVIEW_SEED=config["seed"],
            )
        ),
    )
    send(worker, "key", key)
    send(worker, "grant.json", json.dumps(grant).encode())
    pending.touch(exist_ok=False)
    command(worker, "start")
    print("Worker started paused. Check status and approve this grant explicitly.")


def bind(folder, web, host, password, project):
    # An invited Mac generated its own ID. Only its first, backup-only sample
    # is eligible. A grant cannot move to another project on resume.
    require(str(uuid.UUID(project)) == project)
    require(
        not any(
            (folder / x).exists()
            for x in (
                "binding",
                "grant.json",
                "provider-pending",
                "drained",
                "clients.json",
            )
        )
    )
    org, owner = json.loads((folder / "identity").read_text())
    require(all(str(uuid.UUID(v)) == v for v in [org, owner]))
    tree = json.loads((HERE.parent / "example/package/report.json").read_text())[
        "treeSha256"
    ]
    require(re.fullmatch("[0-9a-f]{64}", tree))
    with tunnel(web, host) as port:
        db = pg(host, port, folder, "b4hub_owner", password, "b4preview")
        eligible = sql(
            db,
            f"""BEGIN READ ONLY;
            SET LOCAL b4hub.org_id='{org}';
            SELECT 1 FROM b4projects.projects AS p
            JOIN public.devices AS d ON p.org_id=d.org_id AND p.writer_id=d.id
                AND p.owner_id=d.user_id AND p.writer_revision=d.revision
            JOIN public.device_tokens AS t ON t.id=p.writer_token AND t.device_id=d.id AND t.org_id=d.org_id
            WHERE p.org_id='{org}' AND p.owner_id='{owner}' AND p.project_id='{project}'
                AND p.generation=1 AND NOT p.preview AND NOT p.paused AND NOT p.writer_released
                AND p.tree_sha256='{tree}' AND p.preview_state='disabled' AND d.platform='macos'
                AND d.revoked_at IS NULL AND t.revoked_at IS NULL;
            COMMIT;""",
        )
        require(eligible == "1", "Expected the invited owner and first reviewed backup")
    with (folder / "binding").open("x") as record:
        record.write(project)
    print("Bound the Mac's reviewed project for this trial")


def operate(svc, folder, state, info, action):
    web = pilot.ssh(folder, info["Instance"])
    worker = pilot.ssh(folder, info["Worker"])
    host = info["Database"]
    if action == "stage":
        return stage(svc, folder, state, web, worker)
    if action == "restart":
        subprocess.run(web + ["sudo docker restart b4-beta-web >/dev/null"], check=True)
        return
    if action in ("pause", "activate"):
        grant = json.loads((folder / "grant.json").read_text())
        require(
            grant["project"] == state["project"]
            and (folder / "provider-pending").exists()
            and not (folder / "drained").exists()
        )
        grant["paused"] = action == "pause"
        return send(worker, "grant.json", json.dumps(grant).encode())
    if action in ("inspect", "drain", "receipts", "resume"):
        if action == "resume":
            require(
                (folder / "provider-pending").exists()
                and not (folder / "drained").exists()
            )
            command(worker, "stop")
        if action == "drain" and (folder / "drained").is_file():
            raw = (folder / "drained").read_bytes()
        else:
            raw = command(
                worker, dict(inspect="status", resume="start").get(action, action)
            )
        if action == "receipts":
            data = subprocess.check_output(
                worker + ["sudo cat /run/b4beta/receipts.json"]
            )
            require(json.loads(data)["project"] == state["project"])
            (folder / "receipts.json").write_bytes(data)
        if action == "drain":
            report = json.loads(raw)
            require(
                report["state"] == "drained"
                and report["outstandingServers"] == 0
                and report["unconfirmed"] == 0
            )
            (folder / "drained").write_bytes(raw)
            subprocess.run(worker + ["sudo rm -f /run/b4beta/key"], check=True)
            (folder / "provider-pending").unlink(missing_ok=True)
        return
    secrets_file = folder / "credentials"
    names = {"app", "owner", "worker", "seed", "store", "read", "secret"}
    if action == "setup" and not secrets_file.exists():
        secrets_file.write_text(json.dumps({k: secrets.token_hex(32) for k in names}))
    config = json.loads(secrets_file.read_text())
    require(
        set(config) == names
        and all(re.fullmatch("[a-f0-9]{64}", v) for v in config.values())
    )
    owner = f"postgres://b4hub_owner:{config['owner']}@{host}:5432/b4preview{TLS}"
    app = f"postgres://b4hub_app:{config['app']}@{host}:5432/b4preview{TLS}"
    if action == "setup":
        return setup(svc, web, folder, info, state, config, owner, app)
    if action == "bind":
        return bind(
            folder, web, host, config["owner"], sys.stdin.readline(100).strip().lower()
        )
    if action in ("enroll", "invite"):
        for name in ["writer", "reader"] if action == "enroll" else ["invitation"]:
            result = admin(web, owner, "enroll --org preview --user tester")
            matched = re.search(r"Enrollment code: ([a-zA-Z0-9]{8}) ", result)
            require(matched, "Invalid enrollment response")
            (folder / name).write_text(matched[1])
        print(
            "Private ten-minute invitation issued"
            if action == "invite"
            else "Two private ten-minute invitations issued"
        )
        return
    if action == "worker":
        return provider(folder, state, host, config, worker)
    require(action == "backup")
    from beta_backup import backup

    with tunnel(web, host) as port:
        env = pg(host, port, folder, "b4hub_owner", config["owner"], "b4preview")
        receipt = backup(
            svc("s3"), state["name"], env, bin_dir=Path(os.environ["B4_BETA_PG_BIN"])
        )
        (folder / "backup.json").write_text(json.dumps(receipt))
        print("Independent backup completed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=Path)
    parser.add_argument("action", choices=ACTIONS)
    args = parser.parse_args()
    try:
        run(args.directory, args.action)
    except subprocess.CalledProcessError as exc:
        sys.exit(
            f"Beta {args.action} failed (exit {exc.returncode}). Retain the private run directory."
        )
