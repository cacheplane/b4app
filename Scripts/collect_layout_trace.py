"""Best-effort fixture diagnostics. Keep time for the full xcresult upload."""
import os
from pathlib import Path
import subprocess
import sys
import time


def trace_seconds(start, job_minutes, now):
    # The clock starts after checkout. Allow 30 s for setup and 90 s for upload.
    return max(0, min(60, start + job_minutes * 60 - now - 120))


def collect(device, path, seconds):
    if not seconds:
        print("::warning::Skipping the layout trace to leave time for the test result upload.")
        return
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("wb") as log:
            subprocess.run([
                "xcrun", "simctl", "spawn", device, "log", "show", "--last", "30m", "--style", "compact",
                "--predicate", 'process == "WorkspaceLayoutHarness" AND eventMessage CONTAINS "LAYOUT-TRACE"',
            ], stdout=log, check=True, timeout=seconds)
    except subprocess.TimeoutExpired:
        print(f"::warning::Layout trace timed out after {seconds}s. Keeping any partial log with test results.")
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"::warning::Could not finish the layout trace. Saving available test results. {error}")


if __name__ == "__main__":
    try:
        started = int(os.environ["MAC_SETUP_STARTED"])
        minutes = int(os.environ["MAC_JOB_MINUTES"])
    except (KeyError, ValueError):
        print("::warning::Skipping the layout trace because the job deadline is unknown.")
    else:
        seconds = trace_seconds(started, minutes, int(time.time()))
        collect(sys.argv[1], Path(".build/iOSLayout/layout-trace.log"), seconds)
