## 2026-12-25: Check the records with one main-tree listing

At d9deba92 the check ran one `git ls-tree` per decision, 346 listings,
plus individual shell utilities for each heading, number and bullet. The
new check uses Python 3, already used by workflow lint. It reads the tree
once and checks each record in the same process. Generation and number
allocation still use the existing shell functions.

With `GIT_TRACE` pointing to a fresh absolute file, `Scripts/docs-index.sh --check`
reported 346 decisions and 291 records before this entry was added. The trace
contained one `built-in: git ls-tree` line. This count does not depend on host load.
All 33 tests in `bats Scripts/tests/docs-index.bats` passed, including an existing
pair on main, a new collision, a renamed decision and malformed records.
