# Stable session import implementation plan

> **For agentic workers:** Use superpowers:subagent-driven-development or superpowers:executing-plans to implement the tasks in order. The checkboxes track verification.

**Goal:** Adopt one named, idle Codex or Claude Code session into the signed-in Mac workspace, with safe retry and a trustworthy first read.

**Architecture:** The adapter validates the runtime identity, project and usable history. The coordinator admits a complete snapshot and the environment service owns the folder assignment. One PostgreSQL transaction commits all local rows, then the coordinator publishes events. The existing change log synchronizes the imported display projection.

**Tech stack:** Swift 6, Swift Testing, PostgreSQL, the two CLI fixtures and the local socket protocol.

---

## Contract and boundaries

Follow the roadmap sections 3.3, 5.1, 5.2 and 10, D-031, D-046, D-119, D-120, D-138, D-238, D-264, D-284 and D-296. A known ID is required. Discovery, bulk import, UI and a separate detach command are deferred. Explicit adoption allows existing thread sync and runtime deletion. Document this before the CLI example and in help. Archive keeps the original.

No fabricated turns, inferred approvals or replayed sends. The result stays ThreadCreate.Result. Admission rejects a missing or changed identity, wrong project, ambiguous source, active or waiting work, malformed or incomplete history and an existing owner including tombstones. State the limitations of file-based liveness and historical authorship. Store the canonical import directory in a local, backup-covered settings record keyed by thread ID. Its presence distinguishes imported history from a new unsent thread without a wire migration. Do not put transcript file paths or credentials in the record.

## 1. Validate runtime history

- [ ] Add regression fixtures in Tests/CodexAdapterTests/Fixtures/fake-codex.py and tests in Tests/CodexAdapterTests/CodexAppServerTests.swift. Exercise 201 turns, repeated cursors, malformed pages and a subagent spanning pages. Run swift test --filter CodexAppServerTests and observe the missing tail before the fix.
- [ ] In Sources/CodexAdapter/CodexProtocol.swift and CodexAdapter.swift, follow nextCursor oldest first under a finite budget. Reject malformed or incomplete pages. Fold combined turns once. Preserve busy, archive and missing errors. Use authenticated runtime account and resume metadata to check imported identity and canonical directory. Check reported activity even when no last turn ID exists.
- [ ] Add Claude fixture cases in Tests/ClaudeAdapterTests for duplicate projects, malformed JSONL, directory and account mismatch, unsafe IDs and an empty result. Run swift test --filter ClaudeSessionTests before implementing.
- [ ] In Sources/ClaudeAdapter/ClaudeAdapter.swift and ClaudeEvents.swift, resolve a unique regular transcript, validate records and available project evidence, and protect imported resume and delete against source changes. Keep valid metadata and older subagent behavior. Never treat a damaged refresh as authoritative.
- [ ] Carry an optional expected import directory on Sources/WorkspaceProtocol/Adapter.swift NativeSessionRef for these local adapter calls. Ordinary refs keep existing defaults. Run both adapter suites and commit tested changes.

## 2. Commit once and recover before the first app turn

- [ ] In Tests/CoordinatorTests/ThreadImportTests.swift reproduce an invalid second payload, two competing clients, lost cache, missing source before first send, wrong folder, changed account and active work. Assert no partial thread, environment or change records and a retry that succeeds. Check duplicate errors include details.threadId.
- [ ] In Sources/WorkspaceStorage/WorkspaceDatabase.swift extract the merge body to accept the existing PostgresConnection. Add one import write with a locked connection revision and scope check, duplicate resolution, optional new environment and folder, thread, local binding and display merge. Use settings for local provenance. No adapter calls or event publication inside the write.
- [ ] In Sources/Coordinator/EnvironmentService.swift resolve the canonical folder under actor isolation and publish a created environment after commit. In Sources/Coordinator/SessionService.swift reject invalid IDs and unusable snapshots before writes. Recheck ownership after suspensions. Keep the stricter per-connection duplicate rule while event routing uses connection plus ID.
- [ ] Read the local binding on history refresh, continuation and Sources/Coordinator/ThreadDeleteService.swift deletion. Rebuild empty imported caches on read. A confirmed missing source preserves cached items and blocks continuation. Transient errors leave the previous state alone. Reject truncated refreshes before any destructive merge.
- [ ] Run swift test --filter 'ThreadImportTests|ContinuityTests|SnapshotMergeTests|ThreadDeleteTests'. Confirm stable row order and IDs across two reconciles and a coordinator restart. Commit the storage and coordinator change together.

## 3. CLI, evidence and delivery

- [ ] Test relative and omitted directories in Tests/AgentWorkspaceCLITests/ThreadImportCommandTests.swift. Resolve relative paths in Sources/AgentWorkspaceCLI/ConversationCommands.swift on the caller side. Explain sync, deletion, project selection and the external writer limitation. Keep JSON output machine readable.
- [ ] Strengthen Tests/CoordinatorTests/ThreadImportLiveTests.swift with a random fact, restart, a recall prompt without the answer and repeated reconciliation. Keep real inference opt-in. Record fixture and live evidence separately.
- [ ] Update README.md, docs/decisions/, docs/verification/, docs/compatibility.md and docs/milestones.md. Check Scripts/docs-index.sh --next and --check. Run swift build, swift test in CI groups and swift format lint --strict --recursive Sources Tests Apps Package.swift. Record failures and unrun live gates explicitly.
- [ ] Inspect the diff, commit and push HEAD to blove/thread-import without force. Verify PR 310 points to the published commit.

## Release checks beyond fixtures

For each provider run the opt-in test against a disposable signed-in session. Confirm native continuity and folder, no duplicate sends, preserved tool history and safe retry after the external writer releases it. On a disposable paired account verify ordered Mac to hub to phone sync, absence of spurious notifications, archive and native deletion. Measure memory, time and sync batches for long histories before any bulk feature.
