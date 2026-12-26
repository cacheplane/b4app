## 2026-12-25: Select the suites for decision tooling

Feed the NUL-delimited, no-renames diff of 7652e723 to 464aefd5 to
Scripts/ci_scope.py. Before, all five outputs were true. Now all five
are false and the lint job remains unconditional. The successful
[queue run](https://github.com/cacheplane/b4app/actions/runs/51879516804)
used 5,033 Mac seconds. Replaying that diff alone would request no Mac.

The regression test failed on the original classifier. It checks the
exception with docs, Hub and UI inputs and requires the full route for
near misses. CI must run every suite for this classifier change itself.
