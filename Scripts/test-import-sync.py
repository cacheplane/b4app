#!/usr/bin/env python3
"""Opt-in import gate. Run Scripts/fetch-postgres.sh first. Requires Apple silicon and an iOS 26 Simulator."""
import argparse
import base64
import os
from pathlib import Path
import platform
import secrets
import socket
import subprocess
import tempfile
import time
import urllib.request
from contextlib import ExitStack, contextmanager

ROOT = Path(__file__).resolve().parents[1]
PG = ROOT / ".build/postgres/bin"
HUB = ROOT / "Hub/target/debug/b4hub"
MODULES = ("WorkspaceProtocol", "WorkspaceSecrets", "WorkspaceClient", "WorkspaceSync", "WorkspaceMirror")


def run(*args, **kwargs):
    return subprocess.run(args, check=True, cwd=ROOT, **kwargs)


def capture(*args, **kwargs):
    return run(*args, stdout=subprocess.PIPE, text=True, **kwargs).stdout.strip()


def port():
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        return listener.getsockname()[1]


def build_phone(build):
    # Link the phone libraries from source, with the same Swift language flags as Package.swift.
    flags = ["xcrun", "--sdk", "iphonesimulator", "swiftc", "-swift-version", "6", "-parse-as-library",
             "-target", "arm64-apple-ios26.0-simulator", "-I", build]
    for module in MODULES:
        run(*flags, "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
            "-enable-upcoming-feature", "InferIsolatedConformances", "-package-name", "b4app",
            "-whole-module-optimization", "-module-name", module, "-emit-module",
            "-emit-module-path", build / f"{module}.swiftmodule", "-emit-library", "-static",
            "-o", build / f"lib{module}.a", *sorted((ROOT / "Sources" / module).rglob("*.swift")))
    run(*flags, "-L", build, *(f"-l{m}" for m in MODULES), "-lsqlite3",
        "Scripts/ImportPhone.swift", "-o", build / "ImportPhone")


@contextmanager
def simulator():
    device = capture("xcrun", "simctl", "create", "B4App Import " + secrets.token_hex(4),
                     "com.apple.CoreSimulator.SimDeviceType.iPhone-17")
    try:
        # ImportPhone is a command-line process. SpringBoard may still be waiting on unrelated
        # first-boot migrations long after the runtime can launch the verification binary.
        run("xcrun", "simctl", "boot", device, timeout=90)
        for _ in range(60):
            probe = subprocess.run(["xcrun", "simctl", "spawn", device, "/usr/bin/true"],
                                   timeout=15, stderr=subprocess.DEVNULL)
            if probe.returncode == 0:
                break
            time.sleep(1)
        else:
            raise TimeoutError("Simulator process launch")
        yield device
    finally:
        run("xcrun", "simctl", "delete", device)


@contextmanager
def child(*args, shutdown_timeout=10, **kwargs):
    with subprocess.Popen(args, cwd=ROOT, **kwargs) as process:
        try:
            yield process
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=shutdown_timeout)
                except subprocess.TimeoutExpired:
                    process.kill()


@contextmanager
def hub(root):
    # Never reuse a development cluster or an enrollment from an existing account.
    pg = root / "pg"
    password = secrets.token_hex(24)
    pwfile = root / "pw"
    pwfile.write_text(password + "\n")
    run(PG / "initdb", "-D", pg, "-U", "postgres", "--auth=scram-sha-256",
        "--pwfile", pwfile, "-E", "UTF8", "--locale=C", stdout=subprocess.DEVNULL)
    db_port = port()
    ctl = [PG / "pg_ctl", "-D", pg, "-w"]
    run(*ctl, "-l", root / "postgres.log", "-o",
        f"-h 127.0.0.1 -k {root} -p {db_port} -F", "start")
    try:
        host = f"127.0.0.1:{port()}"
        url = "http://" + host
        db = f"127.0.0.1:{db_port}/postgres"
        env = {k: v for k, v in os.environ.items() if not k.startswith(("B4HUB_", "DATABASE_"))}
        env.update(DATABASE_ADMIN_URL=f"postgres://postgres:{password}@{db}",
                   DATABASE_URL=f"postgres://b4hub_app:{secrets.token_hex(24)}@{db}",
                   B4HUB_SECRET_KEY=base64.b64encode(secrets.token_bytes(32)).decode(),
                   B4HUB_WEBAUTHN_RP_ID="local.b4.run", B4HUB_SHUTDOWN_WAIT_MS="1000")
        run(HUB, "migrate", env=env)
        run(HUB, "seed", "--org", "imports", "--org-name", "Imports", "--user", "tester",
            "--name", "Test", "--email", "import@example.test", env=env)
        (root / "enroll").write_text(capture(HUB, "enroll", "--user", "tester", env=env).split()[2])
        del env["DATABASE_ADMIN_URL"]
        with child(HUB, "serve", "--bind", host, env=env) as server:
            for _ in range(150):
                if server.poll() is not None:
                    raise RuntimeError("local hub exited")
                try:
                    with urllib.request.urlopen(url + "/readyz", timeout=1) as response:
                        if response.status == 200:
                            break
                except OSError:
                    time.sleep(0.2)
            else:
                raise TimeoutError("local hub readiness")
            yield url
    finally:
        run(*ctl, "stop", "-m", "fast")


def packaged(stack, root, app):
    coordinator = app / "Contents/Helpers/B4AppCoordinator.app/Contents/MacOS/b4app-coordinator"
    run("codesign", "--verify", "--deep", "--strict", app)
    env = {k: os.environ[k] for k in ("HOME", "USER", "PATH", "TMPDIR", "LANG") if k in os.environ}
    env.update(B4APP_RUNTIME_DIR=str(root / "rt"), B4APP_DATA_DIR=str(root / "mac"),
               FAKE_CLAUDE_PROJECTS=str(root / "projects"))
    server = stack.enter_context(child(coordinator, env=env, shutdown_timeout=65))
    deadline = time.monotonic() + 90
    while not (root / "rt/coordinator.sock").exists():
        if server.poll() is not None or time.monotonic() >= deadline:
            raise RuntimeError("packaged coordinator failed to start")
        time.sleep(0.1)
    return server.pid


def check(root, build, device, app):
    with hub(root) as url, ExitStack() as stack:
        pid = packaged(stack, root, app) if app else None
        phone = stack.enter_context(child("xcrun", "simctl", "spawn", device, build / "ImportPhone", root, url))
        env = dict(os.environ, B4APP_IMPORT_TEST_DIR=str(root), B4APP_IMPORT_TEST_URL=url)
        env.pop("B4APP_IMPORT_TEST_PID", None)
        if pid:
            env["B4APP_IMPORT_TEST_PID"] = str(pid)
        with child("swift", "test", "--skip-build", "--filter", "ThreadImportSyncTests", env=env) as mac:
            deadline = time.monotonic() + 360
            while mac.poll() is None or phone.poll() is None:
                # Let the Mac unwind and sign out on a phone failure.
                if mac.poll() not in (None, 0):
                    break
                if time.monotonic() >= deadline:
                    raise TimeoutError("paired import")
                time.sleep(0.25)
            if mac.poll() != 0 or phone.poll() != 0:
                raise RuntimeError(f"paired import failed (Mac {mac.returncode}, phone {phone.returncode})")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path,
                        help="Use a trusted signed app's coordinator with isolated data and a temporary "
                             "loopback account. This stores a test token in Keychain until hub leave.")
    args = parser.parse_args()
    if platform.machine() != "arm64" or not (PG / "initdb").exists():
        raise SystemExit("Requires Apple silicon and Scripts/fetch-postgres.sh")
    os.umask(0o077)
    run("cargo", "build", "--manifest-path", "Hub/Cargo.toml", "--locked", "--bin", "b4hub")
    run("swift", "build", "--disable-automatic-resolution", "--build-tests")
    with tempfile.TemporaryDirectory(prefix="b4import-", dir="/private/tmp") as temp:
        directory = Path(temp)
        build_phone(directory)
        with simulator() as udid:
            check(directory, directory, udid, args.app)
