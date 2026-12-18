#!/usr/bin/env python3
"""Archive disposable Codex threads created by this manual verification run."""
import argparse
import os
import re
import subprocess
import sys


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--created-id", action="append", required=True, metavar="UUID",
                        help="native thread ID created by this run (repeat for each thread)")
    args = parser.parse_args()

    # The CLI also accepts names. Never pass a title, a partial ID or an implicit target.
    ids = dict.fromkeys(value.lower() for value in args.created_id)
    for thread_id in ids:
        if not re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", thread_id):
            parser.error("each --created-id must be a full native thread UUID")
        if thread_id == os.environ.get("CODEX_THREAD_ID", "").lower():
            parser.error("refusing to archive the current session")

    failed = False
    for thread_id in ids:
        try:
            subprocess.run(["codex", "archive", thread_id], check=True, timeout=30,
                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except (OSError, subprocess.SubprocessError) as error:
            print(f"Failed to archive {thread_id} ({error}). Check the CLI and CODEX_HOME.", file=sys.stderr)
            failed = True
        else:
            print(f"Archived {thread_id}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
