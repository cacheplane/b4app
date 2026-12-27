"""Stop expensive queue work on a retired group or a failed required sibling."""
import json
import os
import re
import subprocess
import sys

GATES = ("Hub (Rust)", "B4 runtime integration (aimock)", "Workflow and shell lint")


GROUP = re.compile(r"refs/heads/gh-readonly-queue/main/pr-([1-9][0-9]*)-[0-9a-f]{40}")
QUERY = """
query($owner:String!, $repo:String!, $ref:String!, $pr:Int!) {
  repository(owner:$owner, name:$repo) {
    ref(qualifiedName:$ref) { target { oid } }
    pullRequest(number:$pr) { number mergeQueueEntry { headCommit { oid } } }
  }
}
"""


def retired_group(ref, sha):
    """Require both the Git ref and the queue to have moved on from this commit."""
    group = GROUP.fullmatch(ref)
    if not group or not re.fullmatch("[0-9a-f]{40}", sha):
        return False
    owner, repo = os.environ["GITHUB_REPOSITORY"].split("/")
    number = group[1]
    try:
        response = json.loads(subprocess.check_output([
            "gh", "api", "graphql", "-f", "query=" + QUERY, "-f", "owner=" + owner,
            "-f", "repo=" + repo, "-f", "ref=" + ref, "-F", "pr=" + number,
        ], timeout=10, stderr=subprocess.DEVNULL))
        if "errors" in response:
            return False
        data = response["data"]["repository"]
        pr = data["pullRequest"]
        if pr["number"] != int(number):
            return False
        for item, key in [(data["ref"], "target"), (pr["mergeQueueEntry"], "headCommit")]:
            if item is not None:
                oid = item[key]["oid"]
                if not re.fullmatch("[0-9a-f]{40}", oid) or oid == sha:
                    return False
        return True
    except (OSError, subprocess.SubprocessError, ValueError, TypeError, KeyError):
        print("Could not confirm queue membership. Continuing the queue run.")
        return False


def main():
    if os.environ.get("GITHUB_EVENT_NAME") != "merge_group":
        return 0
    run = int(os.environ["GITHUB_RUN_ID"])
    attempt = int(os.environ["GITHUB_RUN_ATTEMPT"])
    sha = os.environ["GITHUB_SHA"]
    if retired_group(os.environ.get("GITHUB_REF", ""), sha):
        print("::error::Both the queue and its ref have dropped this commit. Stopping Queue Mac.")
        return 1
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
