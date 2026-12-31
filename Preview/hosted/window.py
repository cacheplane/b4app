"""Prepare one private preview window for the existing beta. Offline only."""

import argparse
from datetime import datetime, timedelta, timezone
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import sys
from uuid import UUID, uuid4

from infra.worker import validate_inventory
from stack import require

REPORT = Path(__file__).resolve().parents[1] / "example/package/report.json"
HUB = Path(__file__).resolve().parents[1] / "hub"
TERMS = "b4run-us-release-notes-v1"
EDIT = "src/app/release-notes/index.ts"


def unique_fields(pairs):
    data = dict(pairs)
    require(len(data) == len(pairs))
    return data


def read_json(path):
    require(not path.is_symlink() and path.is_file() and path.stat().st_size <= 65536)
    return json.loads(path.read_text(), object_pairs_hook=unique_fields)


def migration(name, digest):
    # Embed the reviewed files so psql never follows an include from the
    # operator's working directory. Recheck transaction boundaries on edits.
    path = HUB / name
    require(not path.is_symlink() and path.is_file())
    source = path.read_bytes()
    require(sha256(source).hexdigest() == digest)
    return source.decode("utf-8")


def migrations():
    projects = migration(
        "schema.sql", "5dcacb7f4c8586dcb5988c8de4a086f3b4f3c344e9b96049d27eb3e3dd8ffdff"
    )
    offer = migration(
        "beta-offer.sql",
        "165e4bf0bd7ef76ef8d512dfd0dad66f481391f153408acb8d583048a3a8e842",
    )
    # schema.sql has its own top-level transaction. Both migrations must
    # share the transaction opened before the target guard.
    return (
        projects.replace("\nBEGIN;\n", "\n", 1).removesuffix("COMMIT;\n") + "\n" + offer
    )


def render(inventory, org, owner, workspace, builder, now):
    # The only caller-supplied SQL literals are the allowlisted RDS host and
    # two canonical UUIDs. No connection string, project or SQL input.
    validate_inventory(inventory)
    for value in (org, owner, workspace):
        require(
            isinstance(value, str) and str(UUID(value)) == value and UUID(value).int
        )
    require(re.fullmatch(r"sha256:[0-9a-f]{64}", builder))
    require(now.tzinfo is not None)
    report = read_json(REPORT)
    require(
        report["schema"] == "b4-langsmith-pack-v2" and report["target"] == "langsmith"
    )
    require(report["auth"] is True and report["nodeVersion"] == "24")
    require(
        report["graphs"]["/release-notes#agent"] == "./.b4/build/release-notes.ts:graph"
    )
    require(EDIT in (item["path"] for item in report["files"]))
    tree = report["treeSha256"]
    baseline = report["stageSha256"]
    require(all(re.fullmatch("[a-f0-9]{64}", item) for item in (tree, baseline)))
    window = str(uuid4())
    deadline = now.astimezone(timezone.utc) + timedelta(minutes=45)
    expires = deadline.isoformat(timespec="milliseconds").replace("+00:00", "Z")
    grant = dict(
        id=window,
        project=window,
        org=org,
        owner=owner,
        workspace=workspace,
        offer=TERMS,
        tree=tree,
        baseline=baseline,
        image=builder,
        editable=[EDIT],
        expiresAt=expires,
        paused=False,
        maxSubmissions=2,
        maxActiveServers=2,
        spend=dict(maxCents=30, submissionCents=5, hourlyCents=10, maxMinutes=30),
    )

    # psql expands its own connection variables, quoted as literals, outside
    # the dollar-quoted blocks. Checking only the database name cannot tell
    # the two Hub environments apart. Use a direct verify-full connection.
    target = f"""-- Run as b4hub_owner with psql -X and sslmode=verify-full on the reviewed test host.
\\set ON_ERROR_STOP on
BEGIN;
SET LOCAL search_path = pg_catalog;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '20s';
SET LOCAL b4beta.connected_host = :'HOST';
SET LOCAL b4hub.org_id = '{org}';
DO $target$
BEGIN
    IF current_setting('b4beta.connected_host') IS DISTINCT FROM '{inventory["databaseHost"]}'
       OR inet_server_port() IS DISTINCT FROM 5432 OR current_database() <> 'b4hub'
       OR session_user <> 'b4hub_owner' OR current_user <> 'b4hub_owner'
       OR NOT EXISTS (SELECT 1 FROM pg_stat_ssl WHERE pid = pg_backend_pid() AND ssl)
       OR NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = current_database()
                      AND pg_get_userbyid(datdba) = current_user)
       OR EXISTS (SELECT 1 FROM pg_roles WHERE rolname = current_user AND (rolsuper OR rolbypassrls))
    THEN RAISE EXCEPTION 'Expected the verified beta Hub and database owner';
    END IF;
END;
$target$;
"""
    owner_check = f"""
DO $owner$
BEGIN
    PERFORM 1 FROM public.users u JOIN public.orgs o ON o.id = u.org_id
    WHERE u.org_id = '{org}' AND u.id = '{owner}' AND u.deleted_at IS NULL
      AND NOT o.personal AND o.owner_user_id IS NULL
    FOR SHARE OF u, o;
    IF NOT FOUND THEN RAISE EXCEPTION 'Expected an active beta owner in this organization'; END IF;
END;
$owner$;
"""
    offer_check = """
DO $policy$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_class WHERE oid = 'b4beta.offer'::regclass
                   AND pg_get_userbyid(relowner) = current_user AND relrowsecurity AND relforcerowsecurity)
    THEN RAISE EXCEPTION 'Expected owner-controlled offer with forced tenant isolation'; END IF;
END;
$policy$;
"""
    installation = (
        target
        + owner_check
        + """
DO $fresh$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname IN ('b4projects', 'b4beta'))
       OR EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'b4preview_worker')
    THEN RAISE EXCEPTION 'Expected a fresh beta install'; END IF;
END;
$fresh$;
"""
        + migrations()
        + offer_check
        + "COMMIT;\n"
    )
    # The singleton primary key also fences a previous offer hidden by tenant
    # row policies. Never renew a closed or expired offer by replacing it.
    opening = (
        target
        + offer_check
        + owner_check
        + f"""
DO $open$
BEGIN
    -- Never adopt an existing role, even if it currently has no grants.
    CREATE ROLE b4preview_worker NOLOGIN;
    IF EXISTS (SELECT 1 FROM pg_roles r WHERE r.rolname = 'b4preview_worker'
        AND (r.rolsuper OR r.rolbypassrls OR r.rolcreaterole OR r.rolcreatedb OR r.rolreplication
             OR EXISTS (SELECT 1 FROM pg_auth_members WHERE member = r.oid)
             OR has_table_privilege(r.oid, 'b4beta.offer', 'DELETE,TRUNCATE')
             OR has_any_column_privilege(r.oid, 'b4beta.offer', 'SELECT,INSERT,UPDATE')
             OR has_any_column_privilege(r.oid, 'public.users', 'SELECT,INSERT,UPDATE')
             OR has_any_column_privilege(r.oid, 'public.device_tokens', 'SELECT')
             OR has_column_privilege(r.oid, 'b4projects.projects', 'preview', 'UPDATE')
             OR has_column_privilege(r.oid, 'b4projects.projects', 'writer_token', 'SELECT')))
    THEN RAISE EXCEPTION 'Unsafe beta worker role'; END IF;
END;
$open$;

GRANT USAGE ON SCHEMA b4projects, b4beta TO b4preview_worker;
GRANT SELECT ON b4beta.binding TO b4preview_worker;
GRANT SELECT (org_id,owner_id,project_id,generation)
    ON b4projects.authorized_jobs TO b4preview_worker;
GRANT SELECT (org_id,owner_id,project_id,generation,tree_sha256,files)
    ON b4projects.revisions TO b4preview_worker;
GRANT SELECT (org_id,owner_id,project_id,generation,state,receipt), UPDATE (state,receipt,updated_at)
    ON b4projects.jobs TO b4preview_worker;
GRANT SELECT (org_id,owner_id,project_id,generation,preview,preview_state), UPDATE (preview_state)
    ON b4projects.projects TO b4preview_worker;

DO $offer$
DECLARE deadline CONSTANT timestamptz := '{expires}';
BEGIN
    IF deadline <= clock_timestamp() OR deadline > clock_timestamp() + interval '45 minutes'
    THEN RAISE EXCEPTION 'Invalid beta window'; END IF;
    INSERT INTO b4beta.offer (grant_id,org_id,owner_id,terms,tree_sha256,expires_at)
    VALUES ('{window}','{org}','{owner}','{TERMS}','{tree}',deadline);
END;
$offer$;
COMMIT;
"""
    )
    # Closing remains possible after expiry or deletion of the user. Keep
    # the binding intact so the worker can still identify cleanup receipts.
    closing = (
        target
        + offer_check
        + f"""
DO $close$
BEGIN
    UPDATE b4beta.offer SET closed = true
    WHERE grant_id = '{window}' AND org_id = '{org}' AND owner_id = '{owner}'
      AND terms = '{TERMS}' AND tree_sha256 = '{tree}' AND expires_at = '{expires}';
    IF NOT FOUND THEN RAISE EXCEPTION 'Expected the original beta window'; END IF;
END;
$close$;
COMMIT;
"""
    )
    return {
        "grant.json": json.dumps(grant, indent=2) + "\n",
        "install.sql": installation,
        "open.sql": opening,
        "close.sql": closing,
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument(
        "--inventory",
        type=Path,
        required=True,
        help="Reviewed test worker inventory JSON",
    )
    for name in ("org", "owner", "workspace", "builder"):
        parser.add_argument("--" + name, required=True)
    parser.add_argument(
        "--out", type=Path, required=True, help="New absolute output directory"
    )
    args = parser.parse_args(argv)
    try:
        files = render(
            read_json(args.inventory),
            args.org,
            args.owner,
            args.workspace,
            args.builder,
            datetime.now(timezone.utc),
        )
        require(args.out.is_absolute())
        args.out.mkdir(mode=0o700)
        for name, body in files.items():
            fd = os.open(args.out / name, os.O_WRONLY | os.O_EXCL | os.O_CREAT, 0o600)
            with os.fdopen(fd, "w") as handle:
                handle.write(body)
    except (KeyError, OSError, TypeError, ValueError):
        print(
            "Window refused. Check the beta inventory, identifiers, reviewed report and new output directory.",
            file=sys.stderr,
        )
        return 1
    print(
        "Prepared grant.json, install.sql, open.sql and close.sql. No database changes made."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
