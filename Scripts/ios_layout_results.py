"""Report skips and tell CI when the layout run needs no fixture trace."""
import json
import os
import subprocess
import sys
from pathlib import Path


def why(node):
    if node.get("nodeType") == "Failure Message":
        return ": " + " ".join(node.get("name", "").split())
    return next((said for said in map(why, node.get("children", [])) if said), "")


def skipped(node, suite=""):
    name = node.get("name", "")
    if node.get("nodeType") == "Test Case":
        if node.get("result") == "Skipped":
            yield suite + "/" + name + why(node)
        return
    if node.get("nodeType") == "Test Suite":
        suite = name
    for child in node.get("children", []):
        yield from skipped(child, suite)


def passed_once(node):
    """Count only plain passes. A passed case with repetitions can hide a first failure."""
    if node.get("result") != "Passed":
        return 0
    children = node.get("children", [])
    if node.get("nodeType") == "Test Case":
        return int(children == [])
    if node.get("nodeType") not in ("Test Plan", "UI test bundle", "Test Suite"):
        return 0
    counts = [passed_once(child) for child in children]
    return sum(counts) if all(counts) else 0


def clean_run(summary, roots):
    total = summary.get("totalTestCount", 0)
    return (
        summary.get("result") == "Passed"
        and total > 0 and summary.get("passedTests") == total
        and all(summary.get(key) == 0 for key in ("skippedTests", "failedTests", "expectedFailures"))
        and summary.get("testFailures") == []
        and len(roots) == 1 and passed_once(roots[0]) == total
    )


def main(bundle):
    tests = subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle, "--compact",
    ])
    roots = json.loads(tests).get("testNodes", [])
    prefix = "::warning::" if os.environ.get("GITHUB_ACTIONS") == "true" else ""
    for root in roots:
        for test in skipped(root):
            print(prefix + "Skipped, neither passed nor failed: " + test)

    output = os.getenv("GITHUB_OUTPUT")
    summary = Path(bundle + ".summary.json")
    if output and summary.is_file() and clean_run(json.loads(summary.read_text()), roots):
        with open(output, "a") as stream:
            print("clean=true", file=stream)


if __name__ == "__main__":
    main(sys.argv[1])
