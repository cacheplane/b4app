"""Rehearse one synthetic shared-beta project's object recovery entirely offline."""

import argparse
from dataclasses import dataclass
from hashlib import sha256
from io import BytesIO
import json
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory
from zipfile import ZIP_STORED, ZipFile, ZipInfo

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from infra import storage
from stack import ACCOUNT, REGION, require

# No caller-selected bucket, tenant, source file, archive or service endpoint.
NAME = "b4-preview-abcdef123456"
PROJECT = "/".join(f"00000000-0000-4000-8000-{n:012d}" for n in (1, 2, 3))
TREES = {
    1: "79d6dfac2055126a58bb26ada5aff61a44d1c2fbfb1b821437061403a1fa7f64",
    2: "52e3009fcd195733c90e5e07769f682d80f902162fe578815633cffe550d811c",
}
MAX_ARCHIVE = 1024 * 1024  # Only this small fixture.


def versioned(version):
    return isinstance(version, str) and version not in ("", "null")


def digest(body):
    return sha256(body).hexdigest()


class SimulatedBucket:
    """Each (key, version ID) holds bytes or a delete marker. Insertion order is time."""

    def __init__(self, logical):
        bucket = storage.template(NAME)["Resources"][logical]
        self.props = bucket["Properties"]
        self.owner = ACCOUNT
        self.region = REGION
        self.versions = {}
        self.uploads = set()

    def check(self, suffix):
        block = self.props["PublicAccessBlockConfiguration"]
        require(
            self.owner == ACCOUNT
            and self.region == REGION
            and self.props["BucketName"] == NAME + "-" + suffix
            and self.props["VersioningConfiguration"]["Status"] == "Enabled"
            and all(
                block.get(key) is True
                for key in (
                    "BlockPublicAcls",
                    "IgnorePublicAcls",
                    "BlockPublicPolicy",
                    "RestrictPublicBuckets",
                )
            ),
            "Unexpected bucket scope or protections",
        )

    def current(self, key):
        # BackupPolicy has GetObject on data, no listing or GetObjectVersion.
        self.check("data")
        for pair in reversed(self.versions):
            if pair[0] == key:
                require(versioned(pair[1]), "Unversioned source")
                return self.versions[pair]
        raise ValueError("Missing source")

    def append(self, key, body, *, encryption, if_none_match):
        self.check("vault")
        require(encryption == "AES256" and if_none_match == "*")
        require(all(k != key for k, _ in self.versions), "Archive already exists")
        version = f"archive-{len(self.versions) + 1}"
        self.versions[key, version] = body
        return version


def fixture():
    data = SimulatedBucket("Data")
    revisions = {}
    for generation in TREES:
        files = {
            "b4.config.ts": b"export default {};\n",
            "package.json": b'{"name":"rehearsal","private":true}\n',
            "package-lock.json": b'{"name":"rehearsal","lockfileVersion":3}\n',
            "src/index.ts": f"export const revision = {generation};\n".encode(),
        }
        revisions[generation] = []
        for path, body in sorted(files.items()):
            key = PROJECT + "/" + digest(body)
            data.versions.setdefault((key, "first"), body)
            revisions[generation].append((path, digest(body), len(body)))
    return revisions, data, SimulatedBucket("Vault")


def inventory(revisions):
    """Trust the two independently pinned tree hashes, never a bucket listing."""
    require(revisions.keys() == TREES.keys(), "Incomplete project history")
    objects = {}
    for generation, files in revisions.items():
        tree = "b4-project-tree-v1\n"
        for path, sha, size in files:
            require(
                re.fullmatch(r"[A-Za-z0-9._/-]+", path)
                and re.fullmatch(r"[0-9a-f]{64}", sha)
                and type(size) is int
                and 0 <= size <= MAX_ARCHIVE,
                "Unexpected file metadata",
            )
            tree += f"{path}\t{sha}\t{size}\t0\n"
            objects[PROJECT + "/" + sha] = size
        require(digest(tree.encode()) == TREES[generation], "Unexpected tree")
    manifest = json.dumps(
        dict(project=PROJECT, revisions=revisions, trees=TREES), sort_keys=True
    ).encode()
    return manifest, dict(sorted(objects.items()))


def verified(body, size, sha):
    require(
        isinstance(body, bytes) and len(body) == size and digest(body) == sha,
        "Object verification failed",
    )
    return body


@dataclass(frozen=True)
class Pin:
    key: str
    version: str
    size: int
    sha: str


def archive_key(manifest):
    return f"beta/{PROJECT}/{digest(manifest)}.zip"


def pinned(vault, manifest, pin):
    vault.check("vault")
    require(
        pin.key == archive_key(manifest)
        and versioned(pin.version)
        and 0 < pin.size <= MAX_ARCHIVE,
        "Invalid archive pin",
    )
    return verified(vault.versions.get((pin.key, pin.version)), pin.size, pin.sha)


def backup(revisions, data, vault):
    manifest, objects = inventory(revisions)
    buffer = BytesIO()
    with ZipFile(buffer, "w") as archive:
        archive.writestr(ZipInfo("manifest.json"), manifest)
        for key, size in objects.items():
            body = verified(data.current(key), size, key.split("/")[-1])
            archive.writestr(ZipInfo(key), body)
    body = buffer.getvalue()
    require(len(body) <= MAX_ARCHIVE)
    key = archive_key(manifest)
    version = vault.append(key, body, encryption="AES256", if_none_match="*")
    pin = Pin(key, version, len(body), digest(body))
    pinned(vault, manifest, pin)
    return pin


def restore(revisions, vault, pin):
    """No source access. Read only the pinned vault version and restore by digest."""
    manifest, objects = inventory(revisions)
    body = pinned(vault, manifest, pin)
    with TemporaryDirectory(prefix="b4-objects-") as private:
        with ZipFile(BytesIO(body)) as archive:
            expected = {"manifest.json": len(manifest), **objects}
            require(archive.namelist() == list(expected), "Unexpected archive entries")
            for entry in archive.infolist():
                require(
                    entry.compress_type == ZIP_STORED
                    and entry.file_size == expected[entry.filename],
                    "Unexpected archive encoding or size",
                )
            require(archive.read("manifest.json") == manifest, "Wrong project manifest")
            for key, size in objects.items():
                sha = key.split("/")[-1]
                with (Path(private) / sha).open("xb") as output:
                    output.write(verified(archive.read(key), size, sha))
        for key, size in objects.items():
            sha = key.split("/")[-1]
            verified((Path(private) / sha).read_bytes(), size, sha)
    return len(objects)


def cleanup_plan(revisions, data, vault, pin):
    """A separate custodian reviews *all* versions and markers before any removal."""
    manifest, objects = inventory(revisions)
    pinned(vault, manifest, pin)
    plan = []
    for suffix, bucket, allowed in (
        ("data", data, objects),
        ("vault", vault, {pin.key}),
    ):
        bucket.check(suffix)
        require(not bucket.uploads, "Reconcile incomplete uploads first")
        for (key, version), body in bucket.versions.items():
            require(
                key in allowed and versioned(version),
                "Unreviewed key or version",
            )
            plan.append((suffix, key, version, body is None))
    # Remove historical bytes before markers, without making old objects visible.
    return tuple(sorted(plan, key=lambda item: item[-1]))


def erase_simulation(revisions, data, vault, pin, reviewed):
    require(type(data) is type(vault) is SimulatedBucket, "Simulation only")
    count = restore(revisions, vault, pin)
    require(cleanup_plan(revisions, data, vault, pin) == reviewed, "Inventory changed")
    for suffix, key, version, _ in reviewed:
        bucket = data if suffix == "data" else vault
        del bucket.versions[key, version]
    require(all(not b.versions and not b.uploads for b in (data, vault)))
    return count


def rehearse():
    revisions, data, vault = fixture()
    pin = backup(revisions, data, vault)
    # Hide all source and the archive behind delete markers before the restore.
    for bucket in (data, vault):
        for key, version in list(bucket.versions):
            bucket.versions[key, "second"] = bucket.versions[key, version]
            bucket.versions[key, "marker"] = None
    reviewed = cleanup_plan(revisions, data, vault, pin)
    restored = erase_simulation(revisions, data, vault, pin, reviewed)
    markers = sum(item[-1] for item in reviewed)
    return dict(
        mode="offline-simulation",
        revisions=len(revisions),
        restoredObjects=restored,
        removedVersions=len(reviewed) - markers,
        removedMarkers=markers,
        remainingVersions=len(data.versions) + len(vault.versions),
    )


if __name__ == "__main__":
    argparse.ArgumentParser(description=__doc__).parse_args()
    print(json.dumps(rehearse(), sort_keys=True))
