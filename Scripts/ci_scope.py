#!/usr/bin/env python3
"""Read a complete git diff --name-only --no-renames -z and print CI job outputs.

Skip a suite only when every path is known to be outside its inputs. Keep this
list in sync with Package.swift, Tests/iOSLayout/project.yml and Hub's fixtures.
"""
import os
import sys

JOBS = {"apple", "apps", "layout", "hub", "runtime"}

# The layout fixture links only iOS libraries. Its one app source is SyncBanner.swift.
MAC_ONLY = (
    "Sources/AgentWorkspaceCLI/", "Sources/B4Adapter/", "Sources/ClaudeAdapter/",
    "Sources/CodexAdapter/", "Sources/Coordinator/", "Sources/CoordinatorMain/",
    "Sources/NIOTransport/", "Sources/WorkspacePlatform/", "Sources/WorkspaceStorage/",
    "Apps/macOS/", "Tests/macOSSmoke/",
)


def jobs_for(path):
    if any(part in ("", ".", "..") for part in path.split("/")):
        return JOBS
    if path.startswith(("docs/", "Infra/")) or ("/" not in path and path.endswith(".md")):
        return set()
    # Only the always-on lint job runs the record validator and its Bats tests.
    if path in ("Scripts/docs-index.sh", "Scripts/check_docs.py", "Scripts/tests/docs-index.bats"):
        return set()
    # The timing reports read downloaded results. Lint runs their tests and
    # the Swift driver's recording harness. Only the package job runs the driver.
    if path in (
        "Scripts/ci_timings.py", "Scripts/ci_compare.py", "Scripts/ci_database_batch.py",
        "Scripts/tests/test_ci_timings.py", "Scripts/tests/test_ci_compare.py",
        "Scripts/tests/test_ci_database_batch.py", "Scripts/tests/test_swift_batches.py",
    ):
        return set()
    if path == "Scripts/test-swift.sh":
        return {"apple"}
    if path.startswith("Hub/"):
        return {"hub"}
    if path.startswith("Tests/Fixtures/"):
        return JOBS
    if path.startswith("Tests/B4Runtime/"):
        # AgentProtocolArtifactTests checks the runtime lockfile.
        return {"apple", "runtime"}
    # The standalone layout project builds its own host and UI tests. Keep the package
    # job for recursive Swift format lint, including on a Queue Mac.
    if path.startswith("Tests/iOSLayout/"):
        return {"apple", "layout"}
    if path.startswith(MAC_ONLY):
        return {"apple", "apps"}
    if path.startswith("Tests/") and path.split("/")[1].endswith("Tests"):
        # The smoke project bundles fake runtimes from adapter fixture directories.
        return {"apple", "apps"} if "/Fixtures/" in path else {"apple"}
    if path.startswith(("Apps/", "Sources/", "Tests/", "Config/", "Packaging/")) or path in (
        "Package.swift", "Package.resolved", "project.yml"
    ):
        return {"apple", "apps", "layout"}
    return JOBS


def scope(paths):
    needed = set()
    for path in paths:
        needed.update(jobs_for(path))
    return needed if paths else JOBS


def main():
    data = sys.stdin.buffer.read()
    paths = os.fsdecode(data[:-1]).split("\0") if data.endswith(b"\0") else []
    needed = scope(paths)
    for name in sorted(JOBS):
        print(f"{name}={'true' if name in needed else 'false'}")


if __name__ == "__main__":
    main()
