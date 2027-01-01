"""Prepare one private preview window for the existing beta. Offline only."""

import argparse
from datetime import datetime, timedelta, timezone
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from uuid import UUID, uuid4

from infra.worker import validate_inventory
from stack import require

REPORT = Path(__file__).resolve().parents[1] / "example/package/report.json"
HUB = Path(__file__).resolve().parents[1] / "hub"
TERMS = "b4run-us-release-notes-v1"
PROJECT = "b4run-us-project-v2"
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
        "schema.sql", "97637677639710629004732a7e0d689fe643a1b9eab0d68799ceefaabc481b33"
    )
    offer = migration(
        "beta-offer.sql",
        "395ff4bc1ef555cee70b76980654290a59bc6da73a6ed74385e15f985b37818b",
    )
    # schema.sql has its own top-level transaction. Both migrations must
    # share the transaction opened before the target guard.
    return (
        projects.replace("\nBEGIN;\n", "\n", 1).removesuffix("COMMIT;\n") + "\n" + offer
    )


def project_policy(path):
    # Only operator-reviewed reports enter the same compiler as the worker.
    # Never evaluate a project's code. Validate every literal again for SQL.
    require(isinstance(path, Path) and not path.is_symlink() and path.is_file())
    require(path.stat().st_size <= 2 * 1024 * 1024)
    report = json.loads(path.read_text(), object_pairs_hook=unique_fields)
    try:
        result = subprocess.run(
            [
                "node",
                str(Path(__file__).resolve().with_name("project-policy.mjs")),
                str(path.resolve()),
            ],
            check=True,
            capture_output=True,
            text=True,
            timeout=15,
            env={"PATH": os.environ.get("PATH", os.defpath)},
        )
    except subprocess.SubprocessError as error:
        raise ValueError("project policy unavailable") from error
    policy = json.loads(result.stdout, object_pairs_hook=unique_fields)
    require(
        isinstance(policy, dict)
        and set(policy) == {"offer", "tree", "baseline", "recipe", "editable"}
    )
    require(policy["offer"] == PROJECT)
    for name, field in (
        ("tree", "treeSha256"),
        ("baseline", "stageSha256"),
        ("recipe", "recipeSha256"),
    ):
        require(
            re.fullmatch("[a-f0-9]{64}", policy[name]) and policy[name] == report[field]
        )
    validate_editable(policy["editable"])
    return policy


def validate_editable(paths):
    require(
        isinstance(paths, list)
        and 1 <= len(paths) <= 1000
        and paths == sorted(set(paths))
    )
    require(
        all(
            len(path) <= 1024
            and re.fullmatch(r"src/app/(?:[a-zA-Z0-9_() -]+/)*index[.]ts", path)
            for path in paths
        )
    )


def starter_policy():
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
    return dict(offer=TERMS, tree=tree, baseline=baseline, editable=[EDIT])


def guards(inventory, org, owner):
    validate_inventory(inventory)
    for value in (org, owner):
        require(
            isinstance(value, str) and str(UUID(value)) == value and UUID(value).int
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
      AND u.suspended_at IS NULL AND o.suspended_at IS NULL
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
    return target, owner_check, offer_check


def install_sql(inventory, org, owner):
    """Prepare the empty project schema independently of any future window."""
    target, owner_check, offer_check = guards(inventory, org, owner)
    return (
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


WORKER_CHECK = """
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
"""


# The operator rechecks this exact set between opening and enabling a login.
# Only the binding view has a whole-relation grant.
WORKER_GRANTS = (
    ("b4beta.binding", "SELECT", ""),
    ("b4projects.authorized_jobs", "SELECT", "org_id,owner_id,project_id,generation"),
    (
        "b4projects.revisions",
        "SELECT",
        "org_id,owner_id,project_id,generation,tree_sha256,files",
    ),
    (
        "b4projects.jobs",
        "SELECT",
        "org_id,owner_id,project_id,generation,state,receipt",
    ),
    ("b4projects.jobs", "UPDATE", "state,receipt,updated_at"),
    (
        "b4projects.projects",
        "SELECT",
        "org_id,owner_id,project_id,generation,preview,preview_state",
    ),
    ("b4projects.projects", "UPDATE", "preview_state"),
)


def worker_grants():
    return "\n".join(
        f"GRANT {action}{' (' + columns + ')' if columns else ''} ON {table} TO b4preview_worker;"
        for table, action, columns in WORKER_GRANTS
    )


def render(
    inventory,
    org,
    owner,
    workspace,
    builder,
    now,
    *,
    project=None,
    report=None,
    max_submissions=None,
):
    target, owner_check, offer_check = guards(inventory, org, owner)
    require(
        isinstance(workspace, str)
        and str(UUID(workspace)) == workspace
        and UUID(workspace).int
    )
    require(re.fullmatch(r"sha256:[0-9a-f]{64}", builder))
    require(now.tzinfo is not None)
    if project is None:
        require(report is None and max_submissions is None)
        policy = starter_policy()
        max_submissions = 2
    else:
        require(
            isinstance(project, str)
            and str(UUID(project)) == project
            and UUID(project).int
        )
        require(type(max_submissions) is int and max_submissions in (1, 2))
        policy = project_policy(report)
    tree = policy["tree"]
    terms = policy["offer"]
    window = str(uuid4())
    deadline = now.astimezone(timezone.utc) + timedelta(minutes=45)
    expires = deadline.isoformat(timespec="milliseconds").replace("+00:00", "Z")
    grant = dict(
        id=window,
        project=project or window,
        org=org,
        owner=owner,
        workspace=workspace,
        image=builder,
        **policy,
        expiresAt=expires,
        paused=False,
        maxSubmissions=max_submissions,
        maxActiveServers=2,
        spend=dict(
            maxCents=15 * max_submissions,
            submissionCents=5,
            hourlyCents=10,
            maxMinutes=30,
        ),
    )

    # A second project may use only the original worker role for the
    # same owner and workspace, pinned by role OID. An unknown role,
    # including one recreated under the same name, fails CREATE ROLE.
    role = "CREATE ROLE b4preview_worker NOLOGIN;"
    columns = values = matching = ""
    if project is not None:
        role = f"""IF NOT EXISTS (
        SELECT 1 FROM b4beta.offer o JOIN pg_roles r ON r.oid=o.worker_oid
        WHERE r.rolname='b4preview_worker' AND o.terms='{terms}'
          AND o.org_id='{org}' AND o.owner_id='{owner}' AND o.workspace='{workspace}'
    ) THEN
        CREATE ROLE b4preview_worker NOLOGIN;
    END IF;
    IF EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = 'b4projects.jobs'::regclass
               AND polname = 'single_trial')
    THEN RAISE EXCEPTION 'A single trial worker cannot be shared'; END IF;"""
        paths = ",".join("'" + path + "'" for path in policy["editable"])
        columns = ",approved_project_id,workspace,stage_sha256,recipe_sha256,image,editable,max_submissions,worker_oid"
        values = f""",'{project}','{workspace}','{policy["baseline"]}','{policy["recipe"]}',
        '{builder}',ARRAY[{paths}],{max_submissions},'b4preview_worker'::regrole::oid"""
        matching = (
            f" AND approved_project_id = '{project}' AND workspace = '{workspace}'"
        )
    opening = (
        target
        + offer_check
        + owner_check
        + f"""
LOCK TABLE b4beta.offer IN SHARE ROW EXCLUSIVE MODE;
DO $open$
BEGIN
    {role}
{WORKER_CHECK}
END;
$open$;

GRANT USAGE ON SCHEMA b4projects, b4beta TO b4preview_worker;
{worker_grants()}

DO $offer$
DECLARE deadline CONSTANT timestamptz := '{expires}';
BEGIN
    IF deadline <= clock_timestamp() OR deadline > clock_timestamp() + interval '45 minutes'
    THEN RAISE EXCEPTION 'Invalid beta window'; END IF;
    INSERT INTO b4beta.offer (grant_id,org_id,owner_id,terms,tree_sha256,expires_at{columns})
    VALUES ('{window}','{org}','{owner}','{terms}','{tree}',deadline{values});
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
      AND terms = '{terms}' AND tree_sha256 = '{tree}' AND expires_at = '{expires}'{matching};
    IF NOT FOUND THEN RAISE EXCEPTION 'Expected the original beta window'; END IF;
END;
$close$;
COMMIT;
"""
    )
    private_grant = json.dumps(grant, indent=2) + "\n"
    require(len(private_grant.encode()) <= 65536)
    return {
        "grant.json": private_grant,
        "install.sql": install_sql(inventory, org, owner),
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
    parser.add_argument("--project", help="UUID of the approved backup")
    parser.add_argument("--report", type=Path, help="Reviewed pack v2 report")
    parser.add_argument("--max-submissions", type=int, choices=(1, 2))
    args = parser.parse_args(argv)
    try:
        files = render(
            read_json(args.inventory),
            args.org,
            args.owner,
            args.workspace,
            args.builder,
            datetime.now(timezone.utc),
            project=args.project,
            report=args.report,
            max_submissions=args.max_submissions,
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
