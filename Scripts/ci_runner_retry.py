#!/usr/bin/env python3
"""Re-run a CI run's jobs that GitHub never gave a runner, up to twice, and only when nothing else failed.

    Scripts/ci_runner_retry.py 50154793939            # read-only: prints what it would do, as JSON
    Scripts/ci_runner_retry.py 50154793939 --attempt 1   # read-only, as attempt 1 ended
    Scripts/ci_runner_retry.py 50154793939 --apply    # does it (the "CI runner retry" workflow)

GitHub's hosted macOS runners run short, and a macOS job can wait about 30 minutes and then be
cancelled with "The job was not acquired by Runner of type hosted even after multiple attempts". The
job has no runner and no steps, and a job that `needs` it sees its result as `abandoned`. That is a
runner loss; nothing was tested. A run is re-run (`gh run rerun --failed`) only when all of these hold:

  * this is attempt 1 or 2. On attempt 2, the first attempt must have had only runner losses
    and their failed gates, and every runner loss must be a repeat of one of those losses;
  * at least one job is a runner loss: cancelled or failed, no runner, and the "not acquired"
    annotation (a run cancelled by a newer push leaves runnerless jobs without that annotation);
  * every other job that did not pass is a gate (GATES) failing only because a job it checks was lost.
    A job that ran and failed, timed out or was cancelled on a runner is a real result, never retried;
  * the run is still for its branch's head (push and pull_request): re-running an older run would
    take the concurrency group (`ci-<ref>`) from the newer run, and a newer run covers the commit.

A merge-group run is never re-run: the queue removes a pull request as soon as one of its required
checks fails, and deletes the group's branch, so a passing re-run would not put it back. For a group
that only lost runners it comments on the pull request instead, saying it can be queued again.

The decision reads GitHub only; `--apply` is the only path that writes (the re-run or the comment).
"""
import argparse
import json
import re
import subprocess
import sys

MAX_ATTEMPT = 2
NOT_ACQUIRED = "was not acquired by Runner"
PASSED = {"success", "skipped", "neutral"}
# The aggregate jobs in .github/workflows/ci.yml that fail when a job they check did not succeed,
# by name, with the names of the jobs they check (besides "Change scope", which runs on Linux).
# Scripts/tests/test_ci_runner_retry.py checks this against ci.yml.
GATES = {
    "Hub (Rust)": ["Hub checks"],
    "Package build and tests": ["Swift package tests", "Queue Mac"],
    "macOS and iOS app builds": ["App builds", "Queue Mac"],
    "iOS navigation and banner regression tests": ["iOS layout tests", "App builds", "Queue Mac"],
}


def is_runner_loss(job, annotations):
    """A job GitHub cancelled or failed before any runner took it."""
    if job.get("conclusion") not in ("cancelled", "failure") or job.get("runner_name"):
        return False
    return any(NOT_ACQUIRED in (note.get("message") or "") for note in annotations)


def classify(jobs, annotations):
    """Split one attempt's jobs that did not pass into runner losses, gates that failed only because
    of those, and everything else. `annotations` maps a job id to its check run's annotations."""
    lost = [job for job in jobs if is_runner_loss(job, annotations.get(job["id"], []))]
    lost_names = {job["name"] for job in lost}
    by_name = {job["name"]: job for job in jobs}
    gates, other = [], []
    for job in jobs:
        if job.get("conclusion") in PASSED or job["name"] in lost_names:
            continue
        checked = GATES.get(job["name"])
        if (checked and job.get("conclusion") == "failure"
                and any(name in lost_names for name in checked)
                and all(name in lost_names or by_name.get(name, {}).get("conclusion") in PASSED
                        for name in checked)):
            gates.append(job)
        else:
            other.append(job)
    return lost, gates, other


def decide(run, jobs, annotations, branch_head, previous=None):
    """What to do with a completed CI run: {"action": "rerun" | "comment" | "none", "reason": ...}.
    `previous` is the first attempt’s (jobs, annotations) for a second retry.
    `branch_head` is the sha its branch points at now (None when it is gone or not looked up)."""
    def answer(action, reason, **extra):
        return {"run": run["id"], "attempt": run["run_attempt"], "event": run["event"],
                "action": action, "reason": reason, **extra}

    if run.get("status") != "completed":
        return answer("none", "the run has not finished")
    if run["run_attempt"] > MAX_ATTEMPT:
        return answer("none", "automatic retry limit reached")
    if run.get("conclusion") not in ("failure", "cancelled"):
        return answer("none", f"the run's conclusion is {run.get('conclusion')}")
    lost, gates, other = classify(jobs, annotations)
    names = {"lost": [job["name"] for job in lost], "gates": [job["name"] for job in gates],
             "other": [f"{job['name']} ({job.get('conclusion')})" for job in other]}
    if not lost:
        return answer("none", "no job lost its runner", **names)
    if other:
        return answer("none", "a job that is not a runner loss did not pass", **names)
    if run["run_attempt"] == 2:
        if run["event"] == "merge_group" or previous is None:
            return answer("none", "no eligible first attempt", **names)
        original, _, failures = classify(*previous)
        if failures or not set(names["lost"]).issubset({job["name"] for job in original}):
            return answer("none", "only repeated runner losses can be retried twice", **names)
    if run["event"] == "merge_group":
        match = re.search(r"/pr-(\d+)-", run.get("head_branch") or "")
        if not match:
            return answer("none", "a merge group whose pull request is not in its branch name", **names)
        return answer("comment", "the queue dropped the pull request; a re-run would not restore it",
                      pull_request=int(match.group(1)), **names)
    if run["event"] not in ("push", "pull_request"):
        return answer("none", f"event {run['event']} is not re-run", **names)
    if (run.get("head_repository") or {}).get("full_name") != (run.get("repository") or {}).get("full_name"):
        return answer("none", "the run is from a fork", **names)
    if branch_head is None:
        return answer("none", f"{run['head_branch']} is gone", **names)
    if branch_head != run["head_sha"]:
        return answer("none", f"{run['head_branch']} has moved on to {branch_head}", **names)
    return answer("rerun", "every job that did not pass lost its runner", **names)


def comment_body(run, decision):
    lost = ", ".join(decision["lost"])
    return (f"The merge queue's CI run ({run['html_url']}) lost GitHub's macOS runners ({lost}: "
            f"\"The job was not acquired by Runner of type hosted\"), and the queue removed this pull "
            f"request. Nothing failed in it; it can be queued again. (CI runner retry, D-320)")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("run", type=int)
    parser.add_argument("--repo", help="owner/name (default: $GH_REPO or this checkout's)")
    parser.add_argument("--apply", action="store_true", help="re-run or comment, not only say so")
    parser.add_argument("--attempt", type=int,
                        help="judge this earlier attempt instead of the latest (read-only)")
    parser.add_argument("--expected-attempt", type=int,
                        help="ignore a delayed workflow event if the run has already advanced")
    args = parser.parse_args(argv)

    def gh(*command, data=None):
        return subprocess.run(["gh", *command], check=True, capture_output=True, text=True,
                              input=data).stdout

    repo = args.repo or subprocess.run(
        ["gh", "repo", "view", "--json", "nameWithOwner", "-q", ".nameWithOwner"],
        check=True, capture_output=True, text=True).stdout.strip()
    if args.attempt and args.apply:
        parser.error("--attempt only reads")
    path = f"repos/{repo}/actions/runs/{args.run}" + (f"/attempts/{args.attempt}" if args.attempt else "")
    run = json.loads(gh("api", path))
    attempt = run["run_attempt"]
    if args.expected_attempt is not None and args.expected_attempt != attempt:
        print(f"Ignoring attempt {args.expected_attempt}. Run {args.run} is on attempt {attempt}.")
        return 0

    def evidence(number):
        path = f"repos/{repo}/actions/runs/{args.run}/attempts/{number}/jobs?per_page=100"
        page = json.loads(gh("api", path))
        jobs = page["jobs"]
        if len(jobs) != page["total_count"]:
            raise RuntimeError("Incomplete job list. Cannot classify runner losses.")
        annotations = {job["id"]: json.loads(gh("api", f"repos/{repo}/check-runs/{job['id']}/annotations"))
                       for job in jobs
                       if job.get("conclusion") in ("cancelled", "failure") and not job.get("runner_name")}
        return jobs, annotations

    jobs, annotations = evidence(attempt)
    previous = evidence(1) if attempt == 2 and run["event"] in ("push", "pull_request") else None
    branch_head = None
    if run["event"] in ("push", "pull_request") and run.get("head_branch"):
        try:
            branch_head = json.loads(gh("api", f"repos/{repo}/git/ref/heads/{run['head_branch']}"))[
                "object"]["sha"]
        except subprocess.CalledProcessError:
            branch_head = None  # the branch was deleted: nothing to re-run it for
    decision = decide(run, jobs, annotations, branch_head, previous)
    print(json.dumps(decision, indent=2))
    if not args.apply:
        return 0
    if decision["action"] == "rerun":
        gh("run", "rerun", str(args.run), "--failed", "--repo", repo)
        print(f"Re-ran the failed jobs of run {args.run}.")
    elif decision["action"] == "comment":
        number = decision["pull_request"]
        pull = json.loads(gh("api", f"repos/{repo}/pulls/{number}"))
        if pull["state"] != "open":
            print(f"#{number} is {pull['state']}; no comment.")
            return 0
        gh("api", f"repos/{repo}/issues/{number}/comments", "--input", "-",
           data=json.dumps({"body": comment_body(run, decision)}))
        print(f"Commented on #{number}.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
