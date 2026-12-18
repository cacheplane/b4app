## 2026-12-18: Manual verification cleanup

`python3 -m unittest discover -s Scripts/tests -p 'test_archive_test_threads.py'` passed five cases with a fake CLI. They cover exact targets, duplicates, invalid and missing IDs, the current session, a missing executable and continued cleanup after a failed archive.

With codex-cli 0.178.0 in a temporary `CODEX_HOME`, an app-server created two threads in one folder and injected a synthetic message into each. After the writer exited, `thread/read` confirmed both paths under `sessions`. The command archived the first ID. A fresh server read that ID under `archived_sessions` and the second under `sessions`. This check used no model calls or personal history.
