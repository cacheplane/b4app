## 2026-12-15: Session discovery and guarded import

[D-305](../decisions/D-305-session-discovery.md) adds an explicit local read before the existing [D-300 import](../decisions/D-300-session-import-and-recovery.md). This gate covers the coordinator, adapters and client. The Mac import browser remains separate.

### Local tests

- The clean package build including tests passed. The Swift CI groups passed with 707 storage and coordinator tests, 2,236 remaining tests and 13 timing tests. The first two group counts include 7 and 39 skips respectively, including opt-in live and timing cases. The focused discovery, account, import, client and storage run passed 213 tests in 25 suites in 34.7 seconds. These runs overlap. The focused run included the additional source-change test written after the storage and coordinator group began.
- Fixtures covered both providers, caps, malformed records, duplicate IDs, active writers, no-follow file reads, stale profiles, cancellation, ownership including tombstones, and a signed-out retry followed by a second account with the same connection. The legacy coordinator compatibility test observed zero writes when the coordinator did not advertise guard version 1.
- Between discovery and submission, a fixture gained a live writer, disappeared, changed folders and acquired a broken trailing record. Each refusal left the database change sequence and thread and environment lists unchanged. Restoring the source allowed one successful adoption with the same operation ID.
- The first downgrade regression returned a candidate despite an incompatible executable. The fixed reader checks the installed version on each scan and the test now observes no app-server requests. Strict Swift formatting, documentation indexing and whitespace checks passed.

### Provider and device checks

- Codex CLI 0.166.0 ran with a disposable HOME and CODEX_HOME and no credentials. The index-only request returned zero rows for an empty home. A synthetic saved rollout in a fresh home yielded one parentless, non-ephemeral CLI row with the expected thread ID, working directory, integer timestamp and `notLoaded` status. A newly started thread without a saved turn did not appear in a separate probe. Index coverage can be incomplete.
- Claude Code 2.1.282 header and writer registration formats were exercised through fixtures. No personal provider home was scanned and no inference was requested. Authenticated discovery through restart and continuation remains opt-in with `B4APP_LIVE_DISCOVERY=1` alongside the provider flags for `ThreadImportLiveTests`. The [earlier live gate](2026-12-15-session-import-restart-live.md) covers known-ID import.
- `Scripts/test-import-sync.py` passed with a disposable iOS 26.5 Simulator, local Rust hub and synthetic 1,202-item transcript. Discovery left the change sequence and thread list unchanged. The paired phone verified order, truncation, badge, archive, two appended rows and deletion after adoption. The Mac test took 7.8 seconds. Physical devices and push delivery were outside this check.
- Limits bound work per request. The cancellation deadline cannot interrupt a filesystem syscall already in progress. These tests establish neither a release performance baseline nor an exclusive writer lease.
