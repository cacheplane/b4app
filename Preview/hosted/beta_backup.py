"""Operator-only backup of one single-org beta. No runtime or worker import.

Keep the receipt offline. Restore reads only that pinned vault version and
writes only to a new database on the disposable local test cluster and a new
private directory. Never attach the restored Hub credential tables to a service.
"""

import argparse
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import re
import secrets
import select
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import zipfile

import pilot
from stack import ACCOUNT, PREFIX, REGION, require

MAX_ARCHIVE = 128 * 1024 * 1024
MAX_FILES = 8192
UUID = r"[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}"
OBJECT = rf"(?:{UUID}/){{3}}[a-f0-9]{{64}}"
PSQL = ("psql", "-XqAtw", "-v", "ON_ERROR_STOP=1")
# Deterministic per-table digests include every column and all duplicate rows.
# No table values or client connection messages enter operator output.
INVENTORY = r"""
SELECT format($query$
  SELECT json_build_array('table', %L, count(*),
           encode(sha256(convert_to(coalesce(string_agg(h, '' ORDER BY h COLLATE "C"), ''), 'UTF8')), 'hex'))
  FROM (SELECT encode(sha256(convert_to(to_jsonb(t)::text, 'UTF8')), 'hex') AS h
        FROM %I.%I AS t) AS rows
$query$, schemaname || '.' || tablename, schemaname, tablename)
FROM pg_tables WHERE schemaname IN ('public','b4projects')
ORDER BY schemaname COLLATE "C", tablename COLLATE "C"
\gexec
-- A pause before any save has an empty manifest. The tree still hashes
-- the same header as the Mac and project service.
SELECT json_build_array('invalid') WHERE EXISTS (
  SELECT 1 FROM b4projects.revisions AS r
  CROSS JOIN LATERAL (
    SELECT string_agg(concat(f->>'path', E'\t', f->>'sha256', E'\t', f->>'size', E'\t0\n'),
                      '' ORDER BY f->>'path' COLLATE "C") AS manifest,
           bool_and(f->'executable'='false'::jsonb) AS non_executable,
           count(DISTINCT f->>'path') AS paths
    FROM jsonb_array_elements(r.files) AS f
  ) AS tree
  WHERE tree.paths <> jsonb_array_length(r.files)
     OR (tree.paths > 0 AND tree.non_executable IS NOT TRUE)
     OR r.tree_sha256 <> encode(sha256(convert_to(
        E'b4-project-tree-v1\n' || coalesce(tree.manifest,''), 'UTF8')), 'hex')
);
SELECT json_build_array('file', key, bytes)
FROM (
  SELECT DISTINCT concat_ws('/',org_id,owner_id,project_id,f->>'sha256') AS key,
                  (f->>'size')::int AS bytes
  FROM b4projects.revisions CROSS JOIN LATERAL jsonb_array_elements(files) AS f
) AS files ORDER BY key COLLATE "C";
"""


def _sha(data):
    return hashlib.sha256(data).hexdigest()


def _bucket(s3, name, suffix):
    require(re.fullmatch(PREFIX, name) and s3.meta.region_name == REGION)
    target = dict(Bucket=f"{name}-{suffix}", ExpectedBucketOwner=ACCOUNT)
    require(s3.get_bucket_versioning(**target).get("Status") == "Enabled")
    block = s3.get_public_access_block(**target)["PublicAccessBlockConfiguration"]
    require(
        all(
            block.get(key) is True
            for key in (
                "BlockPublicAcls",
                "IgnorePublicAcls",
                "BlockPublicPolicy",
                "RestrictPublicBuckets",
            )
        )
    )
    return target


def _read(s3, target, key, size, digest, version=None):
    require(0 <= size <= MAX_ARCHIVE)
    reply = s3.get_object(
        **target, Key=key, **({"VersionId": version} if version else {})
    )
    body = reply["Body"]
    try:
        require(reply.get("VersionId") not in (None, "", "null"))
        require(version is None or version == reply["VersionId"])
        require(reply["ContentLength"] == size)
        data = body.read(size + 1)
        require(
            len(data) == size and _sha(data) == digest, "Object verification failed"
        )
        return data
    finally:
        body.close()


def _environment(pg_env, *, local_restore=False):
    # Never inherit ambient service files, command options, AWS keys or database credentials.
    required = {"PGHOST", "PGPORT", "PGUSER", "PGDATABASE"}
    allowed = required | {"PGHOSTADDR", "PGPASSWORD", "PGSSLMODE", "PGSSLROOTCERT"}
    require(required <= pg_env.keys() <= allowed)
    host = pg_env["PGHOST"]
    require(pg_env.get("PGHOSTADDR", "127.0.0.1") == "127.0.0.1")
    require(1024 <= int(pg_env["PGPORT"]) <= 65535)
    require(re.fullmatch(r"[a-z][a-z0-9_]{0,62}", pg_env["PGUSER"]))
    if local_restore:
        require(pg_env.keys() == required and host == "127.0.0.1")
        require(pg_env["PGDATABASE"] == pg_env["PGUSER"] == "postgres")
    else:
        require(pg_env["PGDATABASE"] == "b4preview")
        if host != "127.0.0.1":
            require(
                re.fullmatch(
                    r"[a-z0-9-]+\.[a-z0-9-]+\.us-east-2\.rds\.amazonaws\.com", host
                )
            )
            require(
                pg_env.get("PGHOSTADDR") == "127.0.0.1"
                and pg_env.get("PGSSLMODE") == "verify-full"
            )
            require(
                Path(pg_env["PGSSLROOTCERT"]).is_absolute() and pg_env.get("PGPASSWORD")
            )
    return {
        **pg_env,
        "PGPORT": str(pg_env["PGPORT"]),
        "PGCONNECT_TIMEOUT": "10",
        "PGPASSFILE": "/dev/null",
        "PGTZ": "UTC",
        "PGCLIENTENCODING": "UTF8",
        "PGGSSENCMODE": "disable",
        "LC_ALL": "C",
    }


def _run(bin_dir, env, command, data=b""):
    binary = Path(bin_dir) / command[0]
    require(binary.is_absolute() and binary.is_file())
    result = subprocess.run(
        [binary, *command[1:]], env=env, input=data, capture_output=True, timeout=180
    )
    require(
        result.returncode == 0,
        f"{binary.name} failed. Check the isolated cluster and owner rights.",
    )
    return result.stdout


def _sql(bin_dir, env, sql):
    return _run(bin_dir, env, PSQL, sql.encode()).decode().strip()


def _inventory(bin_dir, env, prefix=""):
    rows = [
        json.loads(line) for line in _sql(bin_dir, env, prefix + INVENTORY).splitlines()
    ]
    tables = {row[1]: row[2] for row in rows if row[0] == "table"}
    require(tables.get("public.orgs") == 1 and "b4projects.revisions" in tables)
    objects = {}
    for row in rows:
        if row[0] == "file":
            _, key, size = row
            require(re.fullmatch(OBJECT, key) and key not in objects)
            require(type(size) is int and 0 <= size <= 2 * 1024 * 1024)
            objects[key] = size
    require(len(objects) <= MAX_FILES and sum(objects.values()) <= MAX_ARCHIVE)
    require(len(rows) == len(tables) + len(objects), "Invalid revision manifest")
    return rows, objects


def _snapshot(bin_dir, env):
    # Keep a read-only transaction open for both readers. RDS table owners are
    # subject to FORCE RLS. Scope both connections to the single beta org.
    psql = Path(bin_dir) / "psql"
    require(psql.is_absolute())
    with subprocess.Popen(
        [psql, *PSQL[1:]],
        env=env,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
    ) as holder:
        try:
            holder.stdin.write(b"""
                BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
                SELECT (SELECT id::text FROM public.orgs) || '/' || pg_export_snapshot();
            """)
            holder.stdin.flush()
            require(select.select([holder.stdout], [], [], 30)[0], "Snapshot timed out")
            line = holder.stdout.readline().decode().strip()
            require(
                re.fullmatch(rf"{UUID}/[A-Fa-f0-9]+-[A-Fa-f0-9]+-[0-9]+", line),
                "Expected one beta organization",
            )
            org, snapshot = line.split("/")
            scoped = dict(env, PGOPTIONS=f"-c b4hub.org_id={org}")
            rows, objects = _inventory(
                bin_dir,
                scoped,
                "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; "
                f"SET TRANSACTION SNAPSHOT '{snapshot}';\n",
            )
            require(all(key.startswith(org + "/") for key in objects))
            dump = _run(
                bin_dir,
                scoped,
                (
                    "pg_dump",
                    "-w",
                    "-Fc",
                    "--no-owner",
                    "--no-privileges",
                    "--schema=public",
                    "--schema=b4projects",
                    "--enable-row-security",
                    "--snapshot=" + snapshot,
                ),
            )
            require(dump.startswith(b"PGDMP") and len(dump) <= MAX_ARCHIVE)
            return rows, objects, dump
        finally:
            holder.stdin.close()
            if holder.poll() is None:
                holder.terminate()


def backup(s3, name, pg_env, *, bin_dir):
    """Return a JSON-safe receipt to retain separately from the vault."""
    env = _environment(pg_env)
    require(env["PGHOST"] == "127.0.0.1" or env["PGHOST"].startswith(name + "."))
    data = _bucket(s3, name, "data")
    vault = _bucket(s3, name, "vault")
    captured = int(time.time())
    rows, objects, dump = _snapshot(bin_dir, env)
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_STORED) as archive:
        archive.writestr("database.dump", dump)
        archive.writestr("inventory.json", json.dumps(rows))
        for key, size in objects.items():
            require(buf.tell() + size <= MAX_ARCHIVE)
            archive.writestr(key, _read(s3, data, key, size, key.split("/")[-1]))
    body = buf.getvalue()
    require(len(body) <= MAX_ARCHIVE)
    key = "beta/" + secrets.token_hex(16) + ".zip"
    result = s3.put_object(
        **vault, Key=key, Body=body, IfNoneMatch="*", ServerSideEncryption="AES256"
    )
    version = result["VersionId"]
    require(version not in (None, "", "null"))
    digest = _sha(body)
    _read(s3, vault, key, len(body), digest, version)
    return dict(
        captured=captured,
        name=name,
        key=key,
        version=version,
        sha256=digest,
        size=len(body),
        objects=len(objects),
    )


def check_pin(name, receipt):
    require(
        re.fullmatch(PREFIX, name)
        and receipt["name"] == name
        and re.fullmatch(r"beta/[0-9a-f]{32}\.zip", receipt["key"])
        and re.fullmatch(r"[0-9a-f]{64}", receipt["sha256"])
        and type(receipt["size"]) is int
        and 0 < receipt["size"] <= MAX_ARCHIVE
        and type(receipt["objects"]) is int
        and 0 <= receipt["objects"] <= MAX_FILES
        and isinstance(receipt["version"], str)
        and receipt["version"] not in ("", "null")
    )


def pinned_archive(s3, name, receipt):
    check_pin(name, receipt)
    return _read(
        s3,
        _bucket(s3, name, "vault"),
        receipt["key"],
        receipt["size"],
        receipt["sha256"],
        receipt["version"],
    )


def restore(s3, name, receipt, pg_env, *, bin_dir, directory, offline=None):
    """Verify the offline receipt, rebuild a fresh local DB and export source by digest."""
    env = _environment(pg_env, local_restore=True)
    destination = Path(directory)
    require(
        destination.is_absolute() and destination.parent.resolve() == destination.parent
    )
    require(not destination.exists() and destination.parent.stat().st_mode & 0o077 == 0)
    if offline is None:
        body = pinned_archive(s3, name, receipt)
    else:
        check_pin(name, receipt)
        body = offline.read(receipt["size"] + 1)
        require(len(body) == receipt["size"] and _sha(body) == receipt["sha256"])
    # Refuse unrelated local databases or a forwarded port, even with a valid receipt.
    root = _sql(
        bin_dir,
        env,
        """
        SELECT current_setting('data_directory') WHERE inet_server_addr()='127.0.0.1'
        AND current_setting('listen_addresses')='127.0.0.1'
        AND current_database()='postgres' AND current_setting('is_superuser')='on';
    """,
    )
    require(re.fullmatch(r".*/b4hub-test-[0-9]+/data", root))
    require((Path(root).parent / "port").read_text().strip() == env["PGPORT"])
    db = "b4restore_" + secrets.token_hex(16)
    local = dict(env, PGDATABASE=db)
    with zipfile.ZipFile(io.BytesIO(body)) as archive:
        require(
            all(
                entry.compress_type == zipfile.ZIP_STORED
                for entry in archive.infolist()
            )
        )
        require(sum(entry.file_size for entry in archive.infolist()) <= MAX_ARCHIVE)
        _sql(bin_dir, env, f"CREATE DATABASE {db} TEMPLATE template0;")
        try:
            _sql(bin_dir, env, f"REVOKE ALL ON DATABASE {db} FROM PUBLIC;")
            # The explicit --schema=public dump recreates it. template0 supplies
            # an empty one in this fresh DB. Refuse to remove a nonempty schema.
            _sql(bin_dir, local, "DROP SCHEMA public;")
            _run(
                bin_dir,
                local,
                (
                    "pg_restore",
                    "-w",
                    "--no-owner",
                    "--no-privileges",
                    "--exit-on-error",
                    "--single-transaction",
                    "--dbname",
                    db,
                ),
                archive.read("database.dump"),
            )
            rows, objects = _inventory(bin_dir, local)
            require(
                rows == json.loads(archive.read("inventory.json")),
                "Restored rows differ",
            )
            require(len(objects) == receipt["objects"])
            require(archive.namelist() == ["database.dump", "inventory.json", *objects])
            for key, size in objects.items():
                content = archive.read(key)
                require(len(content) == size and _sha(content) == key.split("/")[-1])
            destination.mkdir(mode=0o700)
            for key in objects:
                target = destination / key
                target.parent.mkdir(parents=True, exist_ok=True)
                with target.open("xb") as output:
                    output.write(archive.read(key))
                require(_sha(target.read_bytes()) == key.split("/")[-1])
        except Exception:
            _sql(bin_dir, env, f"DROP DATABASE {db};")
            raise
    return dict(database=db, objects=len(objects), tables=len(rows) - len(objects))


@contextlib.contextmanager
def _cluster():
    """Own a new local cluster and its source files for one verification."""
    root = Path(tempfile.mkdtemp(prefix="b4verify-", dir="/private/tmp"))
    env = dict(TMPDIR=str(root), PATH="/usr/bin:/bin:/usr/sbin:/sbin")
    script = pilot.ROOT / "Hub/scripts/test-db.sh"
    try:
        reported = subprocess.check_output(
            [script], env=env, stderr=subprocess.PIPE, text=True, timeout=90
        )
        match = re.fullmatch(
            r"export DATABASE_URL=postgres://postgres@127\.0\.0\.1:(\d+)/postgres",
            reported.strip(),
        )
        require(match, "Unexpected disposable database address")
        port = match.group(1)
        (marker,) = root.glob("b4hub-test-*/port")
        require(marker.read_text().strip() == port)
        local = dict(
            PGHOST="127.0.0.1", PGPORT=port, PGUSER="postgres", PGDATABASE="postgres"
        )
        yield local, root
    finally:
        subprocess.run(
            [script, "--stop"], env=env, capture_output=True, timeout=90, check=True
        )
        require(
            not list(root.glob("b4hub-test-*/data/postmaster.pid")),
            f"Check the disposable cluster before removing {root}",
        )
        shutil.rmtree(root)


def _record(path, *, limit=16384):
    info = path.lstat()
    require(
        stat.S_ISREG(info.st_mode)
        and info.st_uid == os.geteuid()
        and info.st_nlink == 1
        and info.st_size <= limit
        and info.st_mode & 0o077 == 0,
        "Use private run records",
    )
    return json.loads(path.read_text())


def _replace_record(path, record):
    with tempfile.NamedTemporaryFile(dir=path.parent, mode="w", delete=False) as tmp:
        json.dump(record, tmp)
        tmp.flush()
        os.fsync(tmp.fileno())
    os.replace(tmp.name, path)


def save_receipt(folder, receipt):
    """Keep private version pins across retries. Never expire or overwrite an older pin."""
    pilot.private(folder)
    check_pin(receipt["name"], receipt)
    pins = folder / "receipts"
    pins.mkdir(mode=0o700, exist_ok=True)
    pilot.private(pins)
    path = pins / (Path(receipt["key"]).stem + ".json")
    with open(path, "x", opener=lambda p, flags: os.open(p, flags, 0o600)) as record:
        json.dump(receipt, record)
        record.flush()
        os.fsync(record.fileno())
    _replace_record(folder / "backup.json", receipt)


def _vault(folder, receipt):
    state = _record(folder / "state")
    require(receipt["name"] == state["name"], "Mismatched run and receipt")
    service = pilot.session()
    desc = pilot.inspect_stack(service, state)
    require(
        desc["StackStatus"] == "CREATE_COMPLETE"
        and any(
            t["Key"] == "Mode" and t["Value"] == "self-service-v1" for t in desc["Tags"]
        ),
        "Expected an active self-service beta stack",
    )
    return service("s3")


def export(folder, output):
    """Stream only to the operator's encryption pipe, never directly to a file or TTY."""
    require(stat.S_ISFIFO(os.fstat(output.fileno()).st_mode))
    receipt = _record(pilot.private(folder) / "backup.json")
    body = pinned_archive(_vault(folder, receipt), receipt["name"], receipt)
    require(output.write(body) == len(body))
    output.flush()


def verify(folder, *, offline=None):
    start = time.monotonic()
    receipt = _record(pilot.private(folder) / "backup.json")
    tools = Path(os.environ.get("B4_BETA_PG_BIN", ""))
    require(
        tools.is_absolute()
        and all(os.access(tools / cmd, os.X_OK) for cmd in ("pg_restore", "psql")),
        "Set B4_BETA_PG_BIN to the absolute PostgreSQL 17 client bin directory",
    )
    s3 = _vault(folder, receipt) if offline is None else None
    with _cluster() as (local, root):
        # Match the actual server to this exact TMPDIR before any restore.
        actual = _sql(tools, local, "SHOW data_directory;")
        require(Path(actual).parent.parent == root)
        result = restore(
            s3,
            receipt["name"],
            receipt,
            local,
            bin_dir=tools,
            directory=root / "source",
            offline=offline,
        )
    # Only record success once the independent database and extracted source are gone.
    summary = dict(
        tables=result["tables"],
        objects=result["objects"],
        source="offline" if offline is not None else "vault",
        finished=int(time.time()),
        elapsedMs=round((time.monotonic() - start) * 1000),
    )
    _replace_record(folder / "recovery.json", dict(summary, sha256=receipt["sha256"]))
    return summary


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(
        description="Verify one pinned backup in a temporary local database."
    )
    parser.add_argument("directory", type=Path)
    parser.add_argument("action", choices=["restore", "export", "offline"])
    args = parser.parse_args()
    try:
        if args.action == "export":
            export(args.directory, sys.stdout.buffer)
            sys.exit(0)
        counts = verify(
            args.directory,
            offline=sys.stdin.buffer if args.action == "offline" else None,
        )
    except Exception as error:
        # Never include PostgreSQL diagnostics, SQL text, source paths or vault payloads.
        raise SystemExit(
            f"Backup {args.action} failed ({type(error).__name__}). Keep the private receipt."
        ) from None
    print("Verified restore and removed the local copies", json.dumps(counts))
