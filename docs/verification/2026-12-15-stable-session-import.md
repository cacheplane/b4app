## 2026-12-15: Stable session import

- **Scope.** D-300 on PR #310. One explicit ID on the signed-in Mac, before discovery and UI. See the [implementation plan](../superpowers/plans/2026-12-15-stable-session-import.md) and [decision](../decisions/D-300-session-import-and-recovery.md).
- **Failure reproduction.** The original path admitted only the first 200 of 201 turns and accepted a damaged transcript. A rejected second display payload left durable records behind. Concurrent clients could receive a duplicate error without the owner's ID. The revised tests drove failures for a valid but shorter refresh, a dropped tool result, an unresolved identity change, an unclosed initial reader and redundant display sync on an unchanged reconcile.
- **Runtime fixtures.** Codex CLI 0.166.0 and Claude Code 2.1.282 shapes. Test the page boundary, malformed or nonterminal history, cyclic cursors, the 100-page limit, a cross-page subagent, account and project changes, duplicate sources, unsafe links and malformed tool output. The runtime process test checks that the fixture process exits. A real writer lock still needs a live test.
- **Coordinator and storage.** Local socket clients, fake executables and throwaway PostgreSQL. Fault injection uses a JSON-escaped NUL in the second message. Verify rollback, sanitized errors, corrected retry, the outbound display records, a stale profile, duplicate ownership, recovery across restart, cache loss before the first app turn, stable row IDs and refusal to delete an ambiguous source. The sync assertion exercises the Mac's outbound filter only.
- **CLI.** Checked `agent-workspace thread import --help` and tests for default, absolute and relative working directories. The notice goes to standard error. The result remains the existing thread shape.
- **Local verification.** `swift build --disable-automatic-resolution` passed. Both package groups passed. Swift Testing reported 699 tests in 99 suites for the storage and coordinator run and 2,167 in 232 suites for the rest, including gated skips. The isolated timing run passed 13 tests in two suites. Strict Swift lint, the documentation index check and `git diff --check` passed. Commands run in the PR checkout with real provider gates unset.

  ```sh
  SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=8 swift test --disable-automatic-resolution --filter '^(WorkspaceStorageTests|CoordinatorTests)\.'
  swift test --skip-build --skip '^(WorkspaceStorageTests|CoordinatorTests)\.'
  B4APP_TIMING=1 swift test --skip-build --filter 'ParserTimingTests|CodeColouringTimingTests'
  swift format lint --strict --recursive Sources Tests Apps Package.swift
  Scripts/docs-index.sh --check
  git diff --check
  ```

- **Still open.** No real provider inference, paired Mac-to-hub-to-phone exercise, or long-history benchmark was run here. The [earlier live run](2026-12-15-thread-import-live.md) covered the original Claude Code implementation. The stronger `ThreadImportLiveTests` exercise random-word recall after restart and two reconciles. Run separately with `B4APP_LIVE_CODEX=1` or `B4APP_LIVE_CLAUDE=1` on a disposable signed-in account. Confirm external writer release, archive and native delete behavior, notification counts and ordered sync across batches before broader rollout.
