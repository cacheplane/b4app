## 2026-12-15: Session import under contention and across devices

[PR #315](https://github.com/cacheplane/b4app/pull/315) extends the [restart gate](2026-12-15-session-import-restart-live.md) for [D-302](../decisions/D-302-import-writers-and-sync.md).

### External writer and restart

Run `B4APP_LIVE_CODEX=1 B4APP_LIVE_CLAUDE=1 swift test --disable-automatic-resolution --filter ThreadImportLiveTests` on a signed-in Mac. Each test makes two inference calls in a disposable project. Both tests passed.

| Runtime | Second process holding the same ID | Result after release |
| --- | --- | --- |
| Codex CLI 0.166.0 | A separate app server resumed the thread and held the native writer lock. | Imported and continued after restart, 22.628 s total |
| Claude Code 2.1.282 | A separate process resumed the session and registered its PID while idle. | Imported and continued after restart, 12.807 s total |

Both attempts while held returned `native_session_busy` and left the database without a thread. After release the same native ID worked. Both providers recalled the exact random word without it appearing in the second prompt. Repeated reconciliation kept stable item IDs. After another restart and clearing only the test thread's display cache, a plain read recovered all four messages from the native session.

The Claude adapter previously accepted a transcript with a live writer. A fixture now covers admission, recovery, steering, sending and deletion with a matching registration. The file stays in place and no send starts. Dead PIDs and unrelated registrations do not block a retry. A registration is evidence of contention, with no guarantee of exclusivity between checks.

### Long histories and incremental refresh

Run `swift test --filter 'ThreadImportTests|SnapshotMergeTests|importedSessionRefusesARegisteredWriter'`. The paged fixture returned 1,201 synthetic turns across seven pages through the adapter, coordinator, PostgreSQL and socket client. Ordered native IDs and sequence numbers matched throughout. Reconciliation kept the display IDs, created no local turns and wrote no display changes.

Appending one row to two cached items previously logged four updates and one insert. The regression now requires just one insert. A subsequent payload edit updates only that field. A genuine reorder can still expose intermediate positions between sync batches.

### Paired phone

Run `Scripts/test-import-sync.py` after `Scripts/fetch-postgres.sh` on Apple silicon with Rust and Xcode's iOS 26 Simulator installed. The script builds the hub and Swift tests, creates an isolated PostgreSQL cluster, enrolls a test Mac, pairs a disposable iPhone 17 Simulator and removes its temporary resources on exit. The phone runs the production account, sync and SQLite mirror code. Both clients use in-memory secret stores.

- The phone completed its initial sync before import. A synthetic Claude transcript then crossed the local Rust hub in batches. On iOS 26.5 the mirror received 1,202 unique rows in sequence with alternating roles, no decode failures, no turns or requests and a zero attention badge. A 1,048,577-byte message remained intact on the Mac and arrived as a truncation marker on the phone.
- Renaming and archiving on the phone reached the Mac and preserved the native fixture. Before the fix a two-item append briefly exposed a sequence as low as −500 on the phone. With the fix the Mac logged exactly two display inserts. The phone retained the original IDs in order and reached 1,204 items. Deleting on the phone reached the Mac and its sweep removed the disposable fixture.
- This checks the data path with synthetic input. It excludes the UI, a physical phone, APNs, a hosted hub and a long session generated through paid inference.
