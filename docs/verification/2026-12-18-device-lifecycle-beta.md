## 2026-12-18: Device lifecycle on the test hub

Built from main at `5a9e11ee`, which includes the [device lifecycle change](https://github.com/cacheplane/b4app/pull/356). The [merge checks](https://github.com/cacheplane/b4app/actions/runs/50240648455) passed and [main CI](https://github.com/cacheplane/b4app/actions/runs/50252893903) passed all ten jobs. The [hub image workflow](https://github.com/cacheplane/b4app/actions/runs/50240648438) deployed to test and skipped production. The test hub returned HTTP 200 from `/readyz`.

### Beta clients

- Xcode 26.6 built macOS 0.1.0 with Developer ID. Strict verification of the app and its nested code passed. The app carries the test domain. The package ran locally with a private data directory, runtime directory and bundled coordinator. The installed app was left in place. Notarization was skipped. Gatekeeper reported `Unnotarized Developer ID`, so this package is unsuitable for distribution.
- Xcode archived iOS 0.1.0 (2612181624) with the iOS 26.5 SDK. The app and widget passed the export entitlement checks. Apple reported zero errors, warning 90725 about the future SDK cutoff, a valid import and build, and `IN_BETA_TESTING` for the internal-only build. A separate group lookup returned HTTP 403.

### Physical checks

The owner installed the TestFlight beta and signed in to the isolated Mac. Its coordinator reported a paired receipt. The test hub returned one current Mac, the original Mac, and the two iPhone registrations present before this test. The newer phone had recent activity. The other phone was last seen in November. Neither was selected for removal.

The owner confirmed that the first pairing followed a manual phone logout. On the next code, a signed-in scan showed “This iPhone is already paired” and the Mac remained in `waiting`. The same four registrations had unchanged revisions. After phone logout and a new scan, the same watch moved from `waiting` to `paired` in 50 seconds. The active iPhone retained its ID with a new revision. The other three revisions were unchanged. The count stayed at four. No pairing codes, credentials or raw identifiers are recorded here.

### Removal

The owner followed the cancel and retry instructions on the physical phone, confirmed passkey authentication and reported that the temporary Mac was removed. The intermediate cancel state was not separately observed. The four threads were still visible on the phone after removal. A device list read on that Mac returned `auth_required` and its coordinator transitioned to `signedOut`. This establishes refusal and sign-out on authenticated access. The observation cannot establish whether the relay alone would have signed it out first. The original Mac was still signed in and connected with the same thread counts and no pending changes. Its older coordinator did not implement the device list command. The isolated app and coordinator were closed, the installed beta was registered again for links and its coordinator still reported a connected relay. The two phone registrations were left intact.

### Thread visibility

Both Mac coordinators reported a connected relay, zero changes waiting to push, no error and the same view settings (quiet threads shown, archives hidden). The original had four active and two archived threads. The owner confirmed four visible threads on the physical phone after the re-pair. The isolated Mac had none, including when querying with archives included.

The Mac skips other Macs' thread writes during remote apply. Only view settings are shared between Macs this way ([D-208](../decisions/D-208-arrangements-and-view-settings.md)). The phone mirror keeps an owning Mac on each thread and lists threads across hosts. The test's second Mac therefore cannot be used as the reference for the original Mac's thread count. No threads were copied or deleted to reconcile the lists.

### Limits of the first pass

The phone observations are owner-reported and the Mac checks use coordinator responses. Thread counts agree after pairing and removal. This did not compare the phone and Mac thread IDs individually or reproduce a discrepancy on the original Mac. The check covered passkey removal from the phone. It did not test Apple sign-in as the removal proof, remote removal of the physical phone, APNs delivery, or a production deployment.

### Mirroring audit

The follow-up started from `81c40a8f` with the original installed Mac beta and the same physical iPhone on build 2612181624. The installed Mac lacked Devices. The phone showed the current iPhone, the older same-name phone and the original Mac. Selecting the older phone showed its suffix and the consequences of removal. Cancel followed by Refresh preserved all three. The rows disappeared during refresh and the scroll position jumped. The phone also referred to “this Mac” in its sign-in instructions.

Both clients showed the same four active titles in order. Pinning on the Mac moved the row on the phone, whose context menu changed to Unpin. Unpinning there restored the Mac list. Enabling Show archived on the phone revealed both imported test threads exactly once on each client. Hiding archives on the Mac restored the four rows on the phone. The phone reported zero undecodable changes, refusals or pending changes.

A temporary draft entered on the phone appeared on the Mac. An isolated edit on the Mac stayed absent on the phone until a pin changed. Both drafts were cleared and the pin was restored. Two independent paths affected the result. The coordinator saved drafts without emitting an event to wake its push loop, leaving the periodic 30-second push as a backstop. The open composer discarded a remote change during its two-second typing guard even when no further change followed.

### Corrections and verification

The device changes are in `534b2993` and the draft changes in `9a0408f1`.

- Device refresh keeps the list in place and disables removal until a fresh response. A failed refresh discards stale rows. The current registration appears first. The shared sign-in guidance works on either platform. The dedicated iOS 26.5 Simulator layout test passed current-device protection, same-name selection, Cancel and refresh position.
- A draft save now schedules the existing coalesced hub push. An idle composer rechecks a deferred remote update, subject to the same thread, navigation, client and account. The isolated coordinator test failed before the change and passed for both edit and clear after it. A single remote edit during the typing guard also failed before the UI fix and passed afterwards. A held read released after a new keystroke left the new text intact and saved it.
- The first broad batch under concurrent builds timed out in the session browser. The focused 64-test run passed. Separate batches passed 97 coordinator tests and 1,199 workspace UI tests. The mirror placeholder test raced the independent command reply and event subscription. It now observes a marker on that subscription before the first read and still requires the exact buffered text once. A frame-size test also timed out in parallel. Serial runs passed all 291 mirror and 174 sync tests. Both timing-sensitive relay cases passed together on three more runs. With builds complete, the final concurrent batches passed all 465 mirror and sync tests and 1,200 workspace UI tests including the added late-read case. The Apple-only removal check used a scripted sign-in sheet and verified the ID, revision and one-time proof.
- The signed package passed `Scripts/test-import-sync.py --app` using a disposable loopback hub, database, simulator and synthetic history extended to 1,204 entries. The check covered the signed-in preview, unchanged ID with a rotated revision after re-pairing, stale confirmation rejection, revocation, re-enrollment with a new ID and independent removal of a second same-name installation. A second run required an isolated Mac draft, a phone edit back to the Mac and a Mac clear observed on the phone before archiving. This passed along with the lifecycle checks.
- The new Mac package passed strict Developer ID signature checks. A rollback archive passed integrity checks. Quit left one change pending. Installation waited until sync was clear and the beta was idle, then replaced the app and restarted its coordinator. The Mac retained its registration, connected relay, four active threads and two archives. Settings identified the Mac first, omitted the revoked test Mac and offered removal only for the two phones. Cancel on the older phone and Refresh preserved both. No additional live registration was removed.
- App Store Connect validated iOS 0.1.0 (2612181858) with warning 90725, accepted the internal-only upload and reported `VALID` and `IN_BETA_TESTING`. The Mac package was signed locally without notarization. No production release was made. Strict Swift format, documentation layout and whitespace checks passed.

### Remaining physical checks

Mirroring paused before installation of build 2612181858 could be verified. The physical refresh and draft observations above are from the earlier build. Repeat Cancel and Refresh on the updated phone, then test isolated edits and clears in both directions. Use one archived test thread for a Mac turn and a phone turn. Check the response count on the original thread, restore its archive state and verify no pending sync. An incoming thread row alone does not establish APNs delivery. The live test thread was still archived with no new turn at the last check. The physical phone was never revoked during the audit.

### Reliability follow-up

The local follow-up on [PR #360](https://github.com/cacheplane/b4app/pull/360) used isolated test data. It made no changes to the installed betas or the hosted account. The changes in [D-327](../decisions/D-327-draft-sync-and-new-device-writers.md) require fresh clients for the next physical pass.

- Reproduced stale writes when leaving an unchanged composer, repeated writes after acknowledgement, replacement of unsaved text after a failed write, loss of a failed edit on navigation, and a stale open composer after a snapshot. All five regressions passed after the fix. A second Mac enrolling during a long poll previously changed a local pin. After the fix only the new phone's title and the shared view settings applied.
- Separate Swift runs passed 116 coordinator-related tests, 465 mirror and sync tests and 1,206 workspace UI tests. Strict formatting and the documentation check passed.
- The original 640 hub tests passed with a disposable PostgreSQL cluster. The additional four-device WebSocket test passed separately. Two same-name Macs served two same-name phones. Removing one phone closed its live connection, dropped its watch and denied reconnect. The other phone continued to receive its own stream and command the first Mac. Rust formatting and strict Clippy passed.
- The expanded `python3 Scripts/test-import-sync.py` gate passed on the final coordinator and iOS Simulator. It stopped the phone sync loop, wrote a draft and title on the Mac, queued a later draft and pin on the disconnected phone, then reopened the SQLite mirror and reconstructed the account with the in-memory credential store. The queued sequence and device identity survived. After another edit and reconnect, both clients agreed on the later phone draft, the Mac title and the phone pin. The Mac clear reached the phone and the outbox drained with zero refusals. The same run verified the 1,204-item history, re-pair, stale revision, replacement and removal checks.
- Reopening the store exercises recovery of committed edits. This does not simulate OS termination before the local save. Concurrent edits to one field retain the winning column clock. No automatic text merge or recovery of unsaved memory after a process exit is promised.

### Updated clients

Both clients were built from `19086e25`. All ten [CI jobs](https://github.com/cacheplane/b4app/actions/runs/50381471845) passed. The iOS layout suite passed all 33 tests, including the device selection, cancellation and refresh test.

- App Store Connect validated iOS 0.1.0 (2612182213) with SDK warning 90725 and zero errors. The export specified internal testing only. Apple returned `VALID` and `IN_BETA_TESTING`.
- The Developer ID signed Mac beta passed strict verification and the expanded `Scripts/test-import-sync.py --app` test in 39 seconds with an isolated hub and Simulator. The local Mac build was not submitted for notarization.
- After verifying the rollback archive and checking for active work and pending changes before and after Quit, the update replaced the beta and restarted only its coordinator. Both installed binaries matched the tested package. The relay reconnected on the original registration with four active threads, two archived threads and no pending changes. The Mac listed itself first, offered removal only for the two iPhones and omitted the revoked test Mac. The older iPhone's confirmation matched its suffix. Cancel and Refresh kept both registrations.

### Mirrored iPhone after the update

The owner confirmed the TestFlight update. Diagnostics showed B4 0.1.0 on iOS 27.2.1, the test hub, zero unreadable rows, no uploads waiting and no refusals. The phone retained its original active registration. Devices showed it first, with no removal action, followed by the original Mac and the older iPhone. The revoked test Mac was absent. The older phone's confirmation showed its own suffix and date. Cancel left all three rows. Refresh updated the Mac's last-seen time without moving the list.

The four active titles matched in order. Showing archives on the Mac added each of the two imported checks once on the phone. After unarchiving just the test thread, an isolated Mac draft reached its open phone composer, a phone clear disabled Send on the Mac, a new phone draft reached the open Mac composer and a Mac clear emptied the focused phone composer. Neither a pin nor a navigation was needed. Hiding archived rows on the phone propagated to the Mac.

The first B4 CLI send exposed a test precondition. The provider session was archived independently. The terminal turn was still prepared, with no native turn ID. Both clients showed “Not sent.” The coordinator's bounded event replay identified the archived session. The generic status alone gives an observer no recovery guidance. The failed attempt does not count as inference or proof of push delivery.

### Live continuation and notifications

On the same physical clients at `19086e25`, the owner authorized restoring the provider archive temporarily. The CLI restored only the selected test session. The Mac beta then submitted one turn and the iPhone sent another through the live relay. Each was acknowledged with a native turn ID and completed with one PINE reply. Both clients showed the original history and exactly two new exchanges. The earlier prepared failure stayed in storage and disappeared from the rendered transcript under D-275.

- The phone opened the first unread reply and the Mac row changed to Read. Activating the Mac window on the second reply cleared the phone's unread dot. The owner reported a separate B4 notification for the first reply. Mirroring showed the synced row and no separate banner. The hosted log query lacked credentials. Automatic withdrawal from the system notification list was not independently observed. All 15 isolated hub push tests passed, including alert and withdrawal delivery through test senders.
- Restoring B4's archive returned both lists to four active threads. The phone showed zero unreadable rows, refusals or pending uploads. The native archive initially failed. An open file handle traced to a provider child of the beta coordinator. With no active work or pending sync, the beta coordinator was restarted. The CLI then restored the native archive. The active session file was absent, the archive file was present, the relay reconnected and the B4 test thread was archived with an empty draft and no pending sync.

### Archived session recovery

The physical run above exposed the gap on `19086e25`. Before the fix, the coordinator fixture lost the archive reason on readback and a hosted transcript rendered the same short note as a generic refusal. [D-328](../decisions/D-328-archived-send-recovery.md) records the new behavior. Future refusals carry a fixed reason. Existing unmarked failures keep the generic note.

- 265 focused Swift tests passed across 15 suites, including coordinator readback, mirror updates, draft preservation, announcements, transcript scrolling and notification state. The 288-point hosted view copied the command and the original message separately into a test recorder. A malformed native ID offered no command. A later turn suppressed the old note.
- Both device layout tests passed on an iPhone 17 Pro Simulator with iOS 26.5. The in-memory mirror opened on the preserved message, the explanation was accessible and the two controls were hittable without overlap. The Devices refresh and cancellation test passed alongside it.
- The recovery controls have fixture and Simulator coverage only. An updated beta is needed to check them on physical devices. No additional live message was submitted for this regression.
