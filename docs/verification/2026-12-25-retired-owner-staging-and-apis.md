## 2026-12-25: Retired owner staging and unused API gate

For [D-357](../decisions/D-357-retire-dormant-owner-staging-and-unused-public-apis.md) and [PR #416](https://github.com/cacheplane/b4app/pull/416), production, test, app, CLI, script, package, configuration, and CI references to the removed symbols were checked. An independent review found no live dependency or CI source pin. The six public surfaces have no tracked production caller; private downstream source dependencies cannot be ruled out by a repository search. No edited file overlaps open PR #415.

Local checks on the proposed source:

- Strict `swift format lint`, `swift build`, and 894 PostgreSQL-backed Storage/Coordinator tests, 58 discovery/preview tests, 3,037 remaining tests, and 13 parser/code-colouring timing tests passed. The temporary test PostgreSQL cluster was stopped.
- `cargo fmt --all -- --check`, all-target workspace Clippy with warnings denied, and the full Hub suite (647 tests) passed. The first full Hub run had one timeout in `a_mac_whose_queue_stays_full_is_relay_timeout_not_offline`; it passed in isolation and in the full rerun. The test's paused-clock race was already documented in [the earlier relay record](2026-11-02-the-hubs-relay-tests-await-events.md). Its assertion was unchanged. The worktree's Hub test database was stopped.
- The generated Xcode project built both the iOS Simulator and macOS app schemes with signing disabled. `git diff --check` passed.

These are build and fixture/integration results. No live provider session or deployment was exercised. PR CI remains a separate merge gate.
