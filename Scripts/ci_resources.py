#!/usr/bin/env python3
"""Run a CI command unchanged and report its process resource usage on macOS and Linux."""
import json
import os
from pathlib import Path
import subprocess
import sys
import time


def measure(command):
    start = time.monotonic()
    with subprocess.Popen(command) as child:
        _, status, usage = os.wait4(child.pid, 0)
        child.returncode = os.waitstatus_to_exitcode(status)
    return child.returncode, {
        "cpu_seconds": round(usage.ru_utime + usage.ru_stime, 3),
        "wall_seconds": round(time.monotonic() - start, 3),
        "peak_rss_mib": round(usage.ru_maxrss / (1048576 if sys.platform == "darwin" else 1024), 2),
    }


def main(label, command):
    status, record = measure(command)
    print("CI resources " + json.dumps(dict(record, step=label, exit_code=status)), flush=True)
    summary = os.getenv("GITHUB_STEP_SUMMARY")
    if summary:
        try:
            with Path(summary).open("a") as out:
                print(f"**{label}** · {record['cpu_seconds']} CPU s · {record['peak_rss_mib']} MiB peak RSS"
                      f" · {record['wall_seconds']} s elapsed · exit {status}\n", file=out)
                print("OS process accounting includes waited children where supported. "
                      "Peak RSS is a high-water mark. Concurrent processes and external services "
                      "are not summed.\n", file=out)
        except OSError as error:
            print(f"::warning::Could not append the resource summary ({error.strerror})")
    return status if status >= 0 else 128 - status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2:]))
