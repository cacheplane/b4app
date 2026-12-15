# Stable session import implementation plan

The tasks below cover the CLI and coordinator implementation in PR #310. The release checks at the end require separate live environments.

**Goal**

Adopt one named, idle Codex or Claude Code session into the signed-in Mac workspace, with safe retry and a trustworthy first read.

**Architecture**

The adapter validates the runtime identity, project and usable history. The coordinator admits a complete snapshot and the environment service owns the folder assignment. One PostgreSQL transaction commits all local rows, then the coordinator publishes events. The existing change log synchronizes the imported display projection.

**Tech stack**

Swift 6, Swift Testing, PostgreSQL, the two CLI fixtures and the local socket protocol.

---

## Contract and boundaries

Follow the roadmap sections 3.3, 5.1, 5.2 and 10, D-031, D-046, D-119, D-120, D-138, D-238, D-264, D-284 and D-296. A known ID is required. Discovery, bulk import, UI and a separate detach command are deferred. Explicit adoption allows existing thread sync and runtime deletion. Document this before the CLI example and in help. Archive keeps the original.

No fabricated turns, inferred approvals or replayed sends. The result stays ThreadCreate.Result. Admission rejects a missing or changed identity, wrong project, ambiguous source, active or waiting work, malformed or incomplete history and an existing owner including tombstones. State the limitations of file-based liveness and historical authorship. Store the canonical import directory in a local, backup-covered settings record keyed by thread ID. Its presence distinguishes imported history from a new unsent thread without a wire migration. Do not put transcript file paths or credentials in the record.

## 1. Validate runtime history

- [x] Add regression fixtures in Tests/CodexAdapterTests/Fixtures/fake-codex.py and tests in Tests/CodexAdapterTests/CodexAppServerTests.swift. Exercise 201 turns, repeated cursors, malformed pages and a subagent spanning pages. Reproduce the missing tail in the fixture and verify the fix with swift test --filter CodexAppServerTests.
- [x] In Sources/CodexAdapter/CodexProtocol.swift and CodexAdapter.swift, follow nextCursor oldest first under a finite budget. Reject malformed or incomplete pages. Fold combined turns once. Preserve busy, archive and missing errors. Use authenticated runtime account and resume metadata to check imported identity and canonical directory. Check reported activity even when no last turn ID exists.
- [x] Add Claude fixture cases in Tests/ClaudeAdapterTests for duplicate projects, malformed JSONL, directory and account mismatch, unsafe IDs and an empty result. Reproduce damaged history with the fixture and run swift test --filter ClaudeSessionTests.
- [x] In Sources/ClaudeAdapter/ClaudeAdapter.swift and ClaudeEvents.swift, resolve a unique regular transcript, validate records and available project evidence, and protect imported resume and delete against source changes. Keep valid metadata and older subagent behavior. Never treat a damaged refresh as authoritative.
- [x] Carry an optional expected import directory on Sources/WorkspaceProtocol/Adapter.swift NativeSessionRef for these local adapter calls. Ordinary refs keep existing defaults. Run both adapter suites and commit tested changes.

## 2. Commit once and recover before the first app turn

- [x] In Tests/CoordinatorTests/ThreadImportTests.swift reproduce an invalid second payload, two competing clients, lost cache, missing source before first send, wrong folder, changed account and active work. Assert no partial thread, environment or change records and a retry that succeeds. Check duplicate errors include details.threadId.
- [x] In Sources/WorkspaceStorage/WorkspaceDatabase.swift extract the merge body to accept the existing PostgresConnection. Add one import write with a locked connection revision and scope check, duplicate resolution, optional new environment and folder, thread, local binding and display merge. Use settings for local provenance. No adapter calls or event publication inside the write.
- [x] In Sources/Coordinator/EnvironmentService.swift resolve the canonical folder under actor isolation and publish a created environment after commit. In Sources/Coordinator/SessionService.swift reject invalid IDs and unusable snapshots before writes. Recheck ownership after suspensions. Keep the stricter per-connection duplicate rule while event routing uses connection plus ID.
- [x] Read the local binding on history refresh, continuation and Sources/Coordinator/ThreadDeleteService.swift deletion. Rebuild empty imported caches on read. A confirmed missing source preserves cached items and blocks continuation. Transient errors leave the previous state alone. Reject truncated refreshes before any destructive merge.
- [x] Run swift test --filter 'ThreadImportTests|ContinuityTests|SnapshotMergeTests|ThreadDeleteTests'. Confirm stable row order and IDs across two reconciles and a coordinator restart. Commit the storage and coordinator change together.

## 3. CLI, evidence and delivery

- [x] Test relative and omitted directories in Tests/AgentWorkspaceCLITests/ThreadImportCommandTests.swift. Resolve relative paths in Sources/AgentWorkspaceCLI/ConversationCommands.swift on the caller side. Explain sync, deletion, project selection and the external writer limitation. Keep JSON output machine readable.
- [x] Strengthen Tests/CoordinatorTests/ThreadImportLiveTests.swift with a random fact, restart, a recall prompt without the answer and repeated reconciliation. Keep real inference opt-in. Record fixture and live evidence separately.
- [x] Update README.md, docs/decisions/, docs/verification/, docs/compatibility.md and docs/milestones.md. Check Scripts/docs-index.sh --next and --check. Run swift build, swift test in CI groups and swift format lint --strict --recursive Sources Tests Apps Package.swift. Record failures and unrun live gates explicitly.
- [x] Inspect the diff, commit and push HEAD to blove/thread-import without force. Verify PR 310 points to the published commit.

## How to verify each guarantee

| Scenario | Expected result | Automated coverage |
| --- | --- | --- |
| A client disconnects or two clients race | At most one local owner. After the first commit a new attempt reports its ID, even for a deleted owner. An overlapping failed attempt can be retried. | `overlappingClientsLearnTheSameOwner`, duplicate and deleted-owner tests. Actual socket loss remains a manual check. |
| Native data changes while the user is importing | Check the current authenticated account, absolute directory, native session ID and available status evidence. Recheck the connection under a lock. Close the initial reader before writing. | Adapter fixtures, `aStaleProfileCannotCommitAnImport`, `initialReadsReleaseTheirWriterOnFailureAndSuccess` |
| History spans pages | Combine the entire ordered history before projecting it. Empty, partial, cyclic and over-budget responses fail without importing a prefix. | `pageBoundariesPreserveEveryTurnInOrder`, `historyFoldsAnAgentOnlyOnceAcrossAllPages`, malformed-page and cursor tests |
| Storage refuses an item | No new environment, folder, thread, binding or outbound changes. The original can be imported again. | `rejectedSecondRowRollsBackTheWholeImportAndCanBeRetried` |
| Reconcile repeats or the source loses data | Stable IDs and no new display changes on an identical refresh. Roll back on an omitted snapshot item or a finished tool reverting to unfinished. | `recoveryBeforeFirstSendSurvivesRestartAndPreservesLastGoodHistory`, `aShortenedTranscriptCannotReopenAFinishedToolOrResyncUnchangedRows` |
| An account changes | A pending turn cannot be settled from a different account. Retrying a known identity failure verifies the runtime before storing a new turn. | `recoveryCannotSettleAnImportedTurnUnderADifferentIdentity`, `aRetryCannotClearAnUnresolvedRuntimeIdentityChange` |
| A second file appears for the same ID | Refuse to choose a file. Deletion leaves both copies alone. | `ambiguousSourceAfterImportCannotBeDeletedByTheSweep` |

The atomic boundary is the importing Mac's database. A response can be lost after commit. The hub receives ordinary change batches. It provides no guarantee of a single atomic update across devices. See [D-300](../../decisions/D-300-session-import-and-recovery.md) and the [verification record](../../verification/2026-12-15-stable-session-import.md).

## Release checks beyond fixtures

For each provider run the opt-in test against a disposable signed-in session. Confirm native continuity and folder, no duplicate sends, preserved tool history and safe retry after the external writer releases it. On a disposable paired account verify ordered Mac to hub to phone sync, absence of spurious notifications, archive and native deletion. Measure memory, time and sync batches for long histories before any bulk feature.
