"""Fail stale PR checks without turning missing worker results into successful skips."""
from datetime import datetime
import json
import os
import re
import subprocess
import sys


def timestamp(value):
    return datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")


def superseded():
    if os.getenv("GITHUB_EVENT_NAME") != "pull_request":
        return False
    number, head = os.getenv("PR_NUMBER", ""), os.getenv("PR_HEAD", "")
    if not re.fullmatch("[1-9][0-9]*", number) or not re.fullmatch("[0-9a-f]{40}", head):
        return False
    try:
        # Compare with the event's source commit, never the synthetic merge SHA.
        # A lagging API response can show the previous head just after a push.
        updated = timestamp(os.environ["PR_UPDATED"])
        path = f"repos/{os.environ['GITHUB_REPOSITORY']}/pulls/{number}"
        pr = json.loads(subprocess.check_output(["gh", "api", path], timeout=5, stderr=subprocess.DEVNULL))
        current = pr["head"]["sha"]
        return ("errors" not in pr and pr["number"] == int(number) and pr["state"] == "open"
                and re.fullmatch("[0-9a-f]{40}", current) is not None and current != head
                and timestamp(pr["updated_at"]) > updated)
    except (OSError, subprocess.SubprocessError, ValueError, TypeError, KeyError):
        print("Could not confirm a newer PR head. Continuing CI.")
        return False


def main():
    if not superseded():
        return 0
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print("superseded=true", file=output)
    print("::error::A newer commit replaced this PR head. Stopping before the build.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
