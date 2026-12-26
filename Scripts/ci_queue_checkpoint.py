"""Stop expensive queue work only on a confirmed failure of a required sibling."""
import json
import os
import subprocess
import sys

GATES = ("Hub (Rust)", "B4 runtime integration (aimock)", "Workflow and shell lint")


def main():
    if os.environ.get("GITHUB_EVENT_NAME") != "merge_group":
        return 0
    run = int(os.environ["GITHUB_RUN_ID"])
    attempt = int(os.environ["GITHUB_RUN_ATTEMPT"])
    sha = os.environ["GITHUB_SHA"]
    path = f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{run}/attempts/{attempt}/jobs?per_page=100"
    # No polling. A missing page, slow API or unavailable token must never suppress a test.
    try:
        body = subprocess.check_output(["gh", "api", path], timeout=10, stderr=subprocess.DEVNULL)
        jobs = json.loads(body)["jobs"]
        if not isinstance(jobs, list):
            raise ValueError()
    except (OSError, subprocess.SubprocessError, ValueError, TypeError, KeyError):
        print("Could not check sibling jobs. Continuing the queue run.")
        return 0

    for job in jobs:
        if (isinstance(job, dict) and job.get("run_id") == run and job.get("run_attempt") == attempt
                and job.get("head_sha") == sha and job.get("status") == "completed"
                and job.get("name") in GATES and job.get("conclusion") in ("failure", "timed_out")):
            print(f"::error::{job['name']} already failed in this attempt. Stopping Queue Mac.")
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
