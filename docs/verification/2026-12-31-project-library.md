## 2026-12-31: Local project review and private preview boundaries

[Decision D-427](../decisions/D-427-project-library.md) ·
[Mac and CLI](../../Preview/PROJECTS.md) ·
[Integration procedure](../../Preview/hosted/INTEGRATION.md)

### Mac and CLI

The unsigned macOS Debug build used a dedicated derived data directory
with app registration and code signing disabled. The focused Swift run
passed across 27 suites after integration with Hub migration 0029.
Swift reported 294 tests and marked four opt-in
acceptance cases skipped. The tests
use temporary folders, a synthetic approval callback and HTTP fixtures.
They cover discovery, folder drops, safe npm inspection, account changes,
wrong-origin refusal, expired or substituted offers, preview opt-out,
restart, quota refusal, writer transfer and separate restore. The CLI
help includes reviewed tree, grant ID and submission cap. Strict Swift
formatting and the documentation index passed.

After the thread history change, the local and CI SwiftPM caches reused
an older recording fixture that referenced the previous thread initializer.
Specifying local history on the three recording reads rebuilt that fixture.
The focused follow-up passed 56 tests across five suites.

Two merge groups timed out waiting for an older transcript page. The
fixture now measures the original height before the scroll can load a
page. The height, request count, reading position and deadline checks
are unchanged. All 64 checks in the combined five-suite run passed.
The individual pagination case passed four further runs.

### Disposable services

- The ordinary Node 24.20 preview suite passed 108 checks with five opt-in
  skips. Hosted operator tests exercise private budget summaries, spend
  after removal, unpriced builds, deadline checks and redaction.
- All 15 supervisor checks passed in the local integration run. The Rust
  service used disposable PostgreSQL, restricted worker permissions and
  loopback storage. Simulated build and LangSmith responses covered two
  reviewed projects, a nested agent edit, an interrupted read, rollback
  replay, expiry during a build, independent removal and trace cleanup
  after deletion. Recovery preserved evidence for work that might have
  reached the provider.
- The Rust companion passed 40 tests, formatting and Clippy with warnings
  denied. A new schema and a v1 upgrade were exercised on disposable
  PostgreSQL through Hub migration 0029. A regression reproduced a commit
  racing account suspension. The final checks covered user and organization
  suspension during upload, phone status and worker eligibility, recovery
  after access returns and continued operator closure while suspended.
  The hosted connection identity checks were simulated.
  The test cluster was stopped.
- Ten backup tests passed with PostgreSQL 17.12 client tools and fake
  object storage, including a round trip between independent local
  clusters. Hosted backup, restoration and storage costs remain untested.

### Still open

Keep the shared beta disabled for this feature until budget and credential
approval. No cloud infrastructure, provider credentials, signing or
production changes were needed. Verify the real builder and provider
inventory, independent backups, deletion and billing during a separately
authorized test. The operator still prepares each private preview window.
Renewal of an ended grant on the same project, physical device checks and
repeat use by an invited tester remain open.
