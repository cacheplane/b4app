"""Local only. Run from the repository root with a Moto 5 server virtualenv.

Build the Swift tests, Hub/target/debug/examples/fixture and the preview image.
Set B4_PREVIEW_BUILD_IMAGE and B4_PREVIEW_DOCKER_SOCKET. Then run

    source <(./Hub/scripts/test-db.sh)
    python Preview/test/rehearse.py
    ./Hub/scripts/test-db.sh --stop

Only the disposable database belongs to this harness. The caller owns the cluster.
"""

import os
import re
import secrets
import signal
import socket
import subprocess
import sys
import tempfile
import time
import uuid
from contextlib import ExitStack
from pathlib import Path


def port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def stop(process, fixture):
    if process.poll() is None:
        process.terminate()
    try:
        code = process.wait(timeout=20)
        if fixture and code:
            raise RuntimeError("Check the test cluster for incomplete fixture cleanup.")
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
        raise


def rehearse(root, stack):
    database = os.getenv("DATABASE_URL", "")
    match = re.fullmatch(r"postgres://postgres@127\.0\.0\.1:(\d{5})/postgres", database)
    if not match or not 54400 <= int(match[1]) < 55400:
        sys.exit("Source the checkout's Hub test database first.")
    image = os.getenv("B4_PREVIEW_BUILD_IMAGE", "")
    docker = Path(os.getenv("B4_PREVIEW_DOCKER_SOCKET", ""))
    if (
        not re.fullmatch(r"sha256:[0-9a-f]{64}", image)
        or not docker.is_absolute()
        or not docker.is_socket()
    ):
        sys.exit("Set a pinned build image ID and an absolute local Docker socket path.")

    # Defer interruptions until the fixture has installed its shutdown handler
    # or the active test has finished cleaning up its container.
    interrupted = False

    def interrupt(*_):
        nonlocal interrupted
        interrupted = True

    def check_interrupt():
        if interrupted:
            sys.exit("Rehearsal interrupted.")

    signal.signal(signal.SIGINT, interrupt)
    signal.signal(signal.SIGTERM, interrupt)
    base = {key: os.environ[key] for key in ("PATH", "HOME", "TMPDIR", "USER") if key in os.environ}
    os.environ.clear()
    os.environ.update(
        PATH=base["PATH"],
        HOME=str(root),
        AWS_REGION="us-east-1",
        AWS_EC2_METADATA_DISABLED="true",
        B4_PREVIEW_BUCKET="b4-local-preview",
    )

    def start(command, listen, **extra):
        check_interrupt()
        child = subprocess.Popen(
            command,
            env={**os.environ, **extra},
            start_new_session=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        stack.callback(stop, child, listen is None)
        for _ in range(200):
            if child.poll() is not None:
                raise RuntimeError(f"{command[0]} failed to start")
            if listen is None:
                if (root / "fixture.json").is_file():
                    return
            else:
                with socket.socket() as sock:
                    if sock.connect_ex(("127.0.0.1", listen)) == 0:
                        return
            time.sleep(0.1)
        raise TimeoutError(f"{command[0]} failed to become ready")

    s3, bucket = port(), os.environ["B4_PREVIEW_BUCKET"]
    endpoint = f"http://127.0.0.1:{s3}"
    start([Path(sys.executable).with_name("moto_server"), "-H", "127.0.0.1", "-p", str(s3)], s3)
    subprocess.run(
        ["node", "Preview/local-services.mjs", "init"],
        env={**os.environ, "B4_PREVIEW_LOCAL_S3": endpoint},
        check=True,
        timeout=30,
    )

    storage = port()
    token = secrets.token_hex(32)
    restore_token = secrets.token_hex(32)
    start(
        ["node", "Preview/storage.mjs"],
        storage,
        B4_PREVIEW_LOCAL_S3=endpoint,
        B4_PREVIEW_STORAGE_PORT=str(storage),
        B4HUB_PROJECT_RESTORE_TOKEN=restore_token,
        B4HUB_PROJECT_STORAGE_TOKEN=token,
    )
    start(
        ["Hub/target/debug/examples/fixture"],
        None,
        DATABASE_URL=database,
        TEST_DIRECTORY=str(root),
        B4HUB_PROJECT_RESTORE_TOKEN=restore_token,
        B4HUB_PROJECT_STORAGE_TOKEN=token,
        B4HUB_PROJECT_STORAGE_URL=f"http://127.0.0.1:{storage}",
    )

    tests = dict(
        base,
        B4_PROJECT_TEST_MODE="local-only",
        B4_PROJECT_TEST_ID=str(uuid.uuid4()),
        B4_PROJECT_TEST_SOURCE=str(Path("Preview/example/project").resolve()),
        B4_PROJECT_TEST_FIXTURE=str(root / "fixture.json"),
    )
    check_interrupt()
    subprocess.run(
        ["swift", "test", "--skip-build", "--filter", "ProjectSyncAcceptanceTests"],
        env=tests,
        start_new_session=True,
        check=True,
        timeout=120,
    )
    check_interrupt()
    tests.update(
        B4_PREVIEW_BUILD_IMAGE=image,
        B4_PREVIEW_DOCKER_SOCKET=str(docker),
        B4_PREVIEW_LOCAL_S3=endpoint,
        B4_PREVIEW_BUCKET=bucket,
        AWS_REGION="us-east-1",
    )
    subprocess.run(
        ["node", "--test", "Preview/test/pilot.test.mjs"],
        env=tests,
        start_new_session=True,
        check=True,
        timeout=360,
    )
    check_interrupt()
    # Run only after the worker has closed every trial receipt.
    subprocess.run(
        ["swift", "test", "--skip-build", "--filter", "ProjectSyncAcceptanceTests/transferAfterRemoval"],
        env={**tests, "B4_PROJECT_TRANSFER_TEST": "after-cleanup"},
        start_new_session=True,
        check=True,
        timeout=120,
    )
    check_interrupt()
    subprocess.run(
        ["node", "Preview/test/recovery-drill.mjs"],
        env={**tests, "TEST_DIRECTORY": str(root)},
        start_new_session=True,
        check=True,
        timeout=180,
    )
    check_interrupt()


if __name__ == "__main__":
    if "CI" in os.environ or "GITHUB_ACTIONS" in os.environ:
        sys.exit("Only run this rehearsal locally.")
    with tempfile.TemporaryDirectory(prefix="b4-project-") as directory, ExitStack() as services:
        rehearse(Path(directory).resolve(), services)
