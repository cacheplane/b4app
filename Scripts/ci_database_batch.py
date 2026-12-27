"""Compare the complete storage/coordinator batch in downloaded CI job logs.

Download each with gh api repos/OWNER/REPO/actions/jobs/JOB_ID/logs > JOB_ID.log.
Use only full Test steps at the same parallelization width and worker type.
"""
import argparse
import json
from pathlib import Path
import re
from statistics import median


def batch(text):
    # Exclude the isolated PostgreSQL warm-up, discovery and non-database processes.
    found = []
    for section in text.split("Test run started.")[1:]:
        if not all(f"Suite {suite} started." in section for suite in
                   ("ActivityQueryTests", "AgentProtocolMigrationTests", "SessionServiceTests")):
            continue
        end = re.search(r"Test run with (\d+) tests in (\d+) suites passed after ([\d.]+) seconds", section)
        if not end or "recorded an issue" in section[:end.start()]:
            raise ValueError("Failed or incomplete database batch")
        found.append(dict(tests=int(end[1]), suites=int(end[2]), seconds=float(end[3]),
                          isolation_checked="Suite TemporaryWorkspaceTests passed after" in section[:end.start()]))
    if len(found) != 1:
        raise ValueError("Expected one complete database batch per job")
    return found[0]


def comparison(before, after):
    runs = {key: {name: batch(text) for name, text in logs.items()}
            for key, logs in (("before", before), ("after", after))}
    baseline = max(row["tests"] for row in runs["before"].values())
    if any(row["tests"] < baseline or not row["isolation_checked"] for row in runs["after"].values()):
        raise ValueError("Missing tests or fixture isolation checks in the new batch")
    medians = {key: median(row["seconds"] for row in group.values()) for key, group in runs.items()}
    return dict(median_seconds=medians, seconds_saved=round(medians["before"] - medians["after"], 3), runs=runs)


def read(paths):
    return {str(path): path.read_text() for path in paths}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for group in ("before", "after"):
        parser.add_argument("--" + group, nargs="+", type=Path, required=True)
    args = parser.parse_args()
    try:
        print(json.dumps(comparison(read(args.before), read(args.after)), indent=2))
    except ValueError as error:
        parser.error(str(error))
