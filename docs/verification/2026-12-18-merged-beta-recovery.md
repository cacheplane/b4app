## 2026-12-18: Session recovery on the merged beta clients

[PR #360](https://github.com/cacheplane/b4app/pull/360) passed ten [pull request jobs](https://github.com/cacheplane/b4app/actions/runs/50409821055) and merged at [9dc8cea8](https://github.com/cacheplane/b4app/commit/9dc8cea8609e52b549ca596056d30897b7655df5). Both beta clients were built from that merge. All ten [main CI jobs](https://github.com/cacheplane/b4app/actions/runs/50415925844) passed, including 34 iOS layout tests. The [hub workflow](https://github.com/cacheplane/b4app/actions/runs/50415925851) passed the image checks and deployed to the test hub. Production deployment was skipped.

### Release checks

- The Developer ID signed Mac beta 0.1.0 passed strict nested signature checks and the packaged import gate against a temporary hub, coordinator account and Simulator. The test recovered an offline draft and pin, kept the Mac title, cleared the draft, restored ordered history and removed a same-name registration. No local Mac package was submitted for notarization or distributed in this run.
- After verifying a rollback ZIP, the upgrade checked the beta for pending sync and active work before quitting and again before stopping its coordinator. The installed app, CLI and coordinator matched the tested binaries. The same Mac registration reconnected with four active and two archived threads. The revoked test Mac stayed revoked.
- The phone app and widget passed export entitlement checks. The beta IPA used internal testing only. Apple validated and accepted 0.1.0 (2612190010) with zero errors and warning 90725 for SDK 26.5. App Store Connect reported VALID and IN_BETA_TESTING. The owner confirmed installing that build on the physical iPhone.

### Archived send

Only the imported Maple test thread was restored in B4. With the native session still archived, one Mac CLI send failed before acceptance. The coordinator showed a prepared failed turn with no native ID, one saved message and the fixed archive reason. The Mac displayed the explanation and both actions. Pasting each into B4 search verified a restore command with a canonical session UUID and the separate original message. Neither button submitted a message.

The mirrored physical iPhone displayed the preserved prompt, the explanation, Terminal instructions and both buttons. After leaving and reopening the thread, both actions remained available. Each tap showed “Copied” on the chosen action. On the phone the shorter first label moved the adjacent button left until the feedback expired. Only the Mac clipboard was checked by pasting into search.

The native CLI restored the same provider session. One explicit retry from the Mac produced exactly one CEDAR reply with a native turn ID. The phone and Mac both showed Maple as unread, with the thread closed. The refused turn remained in storage.

### Notification and cleanup

The automated Mac Notification Center check found no matching Maple entry before or after submission. The iPhone showed an unread dot and the Mac showed “Replied”. The physical check therefore used the phone’s notification list directly, with the owner observing it before and after the read.

The initial native archive attempt failed while the beta coordinator's provider still held the file. With no active work or pending sync, restarting just the beta coordinator released it. The native archive then succeeded. The active copy was absent, the archive was present and the CLI restored the B4 archive. The original registration reconnected with four active and two archived threads, an empty test draft and no pending sync. The new reply remained unread for a notification check.

The owner confirmed that the physical iPhone's notification list contained “Import check · Maple — Replied” while the assistant reply remained unread. The Mac opened the archived thread through search and showed one CEDAR exchange. The earlier refused prompt and its controls had disappeared under D-275. The read marker did not advance through that automated window interaction. The Mac requires an active window, which this automation could not establish. The test therefore used the coordinator's ordinary `thread.markRead` command for the exact completed turn. The marker matched the turn and pending sync returned to zero. This verifies the explicit read path. Automatic read-on-focus for this archived thread remains unconfirmed on the physical Mac.

After the read synced, the owner verified that the Maple alert disappeared from the physical iPhone's Notification Center without tapping or dismissing it and without reopening B4. This confirms automatic withdrawal on hardware. No additional turn was needed. The temporary Mac notification checker was removed.

On the verification branch, 62 attention model and mirror notification tests passed. The new fixture opened an archived thread both while active and while behind another window. The model left the hidden reply unread and sent one read for the latest turn when visible, preserving the archive in both cases. The fixture supplies the visibility flag directly. It does not exercise macOS window activation.

### Archived read-on-focus investigation

The earlier physical check did not establish why that particular automated open stayed unread. A separate, reproducible failure involved a reply already read once by the same window. The old model kept suppressing the read after another client cleared the marker. Both the refocus and reopen model cases failed before [D-329](../decisions/D-329-read-markers-on-refocus.md). A third case caught a repeat Find selection that left the thread ID unchanged.

The Mac smoke test mounts the shipped workspace view with a private coordinator, PostgreSQL and a seeded completed reply. It opens a workspace-archived thread from Find and checks the marker through an independent client. A second window takes focus while the client marks the reply unread. An observer waits until the hidden detail has received the change. The test confirms the marker is still empty, closes that window and waits for the stored marker. It then leaves the thread, clears the marker again and reopens through Find. All reads check that the thread remains archived.

The first local launch timed out enabling automation before any test ran. After the runner started, the original model passed first open but failed on refocus. The patched model passed the same journey. The test supplies neither the visibility flag nor the positive read marker. It uses fixture history and no live provider calls.

A wider UI run exposed a second failure. An outstanding refresh could replace the new read marker with an old unread snapshot. A model test held both responses and reproduced the failure in both completion orders. The fix keeps the intervening marker in both the sidebar and the open detail when the snapshot still carries the starting value.

The final shared UI and mirror run passed 1,507 tests in 137 suites. The archived journey passed in all three full Mac smoke runs on the patched model. In the run alongside the Swift tests, a separate keyboard import case timed out waiting for Escape to leave review. The standalone rerun passed all nine Mac tests without changes to import. Strict Swift lint and the documentation index check passed.

To repeat locally, run `swift test --filter 'WorkspaceUITests|WorkspaceMirrorTests'` and then `./Scripts/test-macos-smoke.sh B4APP_SMOKE_DESKTOP_WIDTH=1000`. The two-window case is `PaletteSmokeTests.testFindReadsAnArchivedReplyAgainAfterAnotherClientMarksItUnread`. The installed beta predates this fix.
