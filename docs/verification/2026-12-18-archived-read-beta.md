## 2026-12-18: Archived read-on-focus in the signed Mac beta

[PR #362](https://github.com/cacheplane/b4app/pull/362) merged as [68cebb09](https://github.com/cacheplane/b4app/commit/68cebb09b8ffb1bad4438ebad6a8abe45217800a). All ten [main CI jobs](https://github.com/cacheplane/b4app/actions/runs/50434291001) passed. This follows the [earlier beta notification test](2026-12-18-merged-beta-recovery.md) and the two-window regression in [D-329](../decisions/D-329-read-markers-on-refocus.md).

### Upgrade

Built Mac beta 0.1.0 with Developer ID from that exact commit. This local build was neither submitted for notarization nor distributed. The rollback ZIP extracted successfully, passed strict nested signature validation and matched the previous app, coordinator and CLI binaries. The beta reported no active work or pending sync before quitting and again before coordinator shutdown. The installed app passed strict nested signature validation and its three executables matched the new package. The existing Mac registration reconnected to the test hub with four active and two archived threads.

### Repeated reads

Maple started with six turns, a read marker on the last completed turn, an empty draft and both the workspace and provider archives intact. A separate coordinator client cleared only the marker. That client never set a positive marker.

1. With archives hidden, Find opened the archived thread in the installed beta. The transcript loaded while macOS reported the app inactive. The persisted marker stayed empty. Bringing the installed beta to the foreground advanced the marker to the exact completed turn and pending sync returned to zero.
2. With the same transcript loaded, B4 Settings took focus. The separate client cleared the marker again. Activating B4 with Settings in front left it empty. Closing Settings and activating the transcript restored the marker on the same turn. Neither archive changed and the turn count stayed at six.

This reproduced the distinction between loading a thread and actually giving its window focus. The earlier automated open did not record the foreground process, so its cause remains uncertain.

### Live reply and withdrawal

The signed-in iPhone in Mirroring and the Mac showed four active threads before the test. Only Maple was restored in the native provider and in B4. Each list gained one read Maple row. A single send from the Mac coordinator returned one FIR reply with a native turn ID in the same provider session. Both clients showed “Replied just now”. The mirrored iPhone displayed the unread dot. The B4 archive was restored before reading. Enabling Show archived on the phone revealed Maple still unread on both devices. Hiding the archives again returned the phone to four rows.

The provider still held the session file open. After confirming the Mac was idle and caught up, the beta coordinator alone was restarted. The native archive command then succeeded. The file was present only in the archive.

The owner confirmed that the physical iPhone's Notification Center listed the Maple “Replied” alert. Find on the Mac opened the archived transcript and displayed the new exchange. An independent coordinator read still returned the previous marker while the Mac app was inactive. Activating the installed Mac app advanced the marker to the seventh turn, the FIR reply, without a manual read command. Pending sync reached zero.

The owner confirmed the alert disappeared from the physical iPhone's Notification Center without opening B4, tapping the alert or dismissing it. Mirroring then showed Maple without an unread dot while Harbor retained its dot. The Mac independently showed the same read states. The phone never opened Maple during the test. The notification list was checked directly on the device by the owner. Mirroring verified the B4 rows.

### Cleanup

The native provider and B4 both had Maple archived again. The original view setting was restored from the phone. Both lists showed four active threads, the Mac still counted two archived threads and its coordinator reported no active work or pending sync. Maple had an empty draft and exactly one new prompt and one matching FIR reply. No new iPhone build was installed for this check.
