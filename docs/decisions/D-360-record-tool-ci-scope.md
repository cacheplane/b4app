## 2026-12-25 (Decision and verification tooling)

- **D-360 Keep three record-tooling files in the always-on lint job (amends D-358).** Only `Scripts/docs-index.sh`, `Scripts/check_docs.py` and `Scripts/tests/docs-index.bats` are exempt from triggering builds. Lint still checks the decision and verification records, shell scripts, Python tests and Bats suites. Take the union for every changed path, including both sides of a rename. Other scripts and workflows still select every suite, and main still runs clean.
