## 2026-12-18: Background tasks on the physical iPhone

The first check of background tasks on a real iPhone (D-308, D-310), against a real Mac and the test hub. It follows `docs/verification/2026-12-17-background-tasks-running-mac-app.md`, which covered the Mac.

### Builds

- iPhone: beta 0.1.0 (2612190010) from TestFlight, built from main `9dc8cea8` (`docs/verification/2026-12-18-merged-beta-recovery.md`).
- Mac: the beta flavour installed by that same release run from `9dc8cea8`, against `hub.test.b4.run`.
- Claude Code 2.1.282.

### Method

Claude drove the phone through iPhone Mirroring with the Mac's accessibility interface, in the background. The owner tapped the notification on the phone, because Mirroring sends the phone's notifications to the Mac's Notification Center, which the driver cannot reach. The Claude Code thread was the one that had run the earlier Mac checks, so its Ended section already held three rows.

### Checks

| # | Check | Observation | Result |
|---|---|---|---|
| 1 | Tasks started from the phone | A message sent from the phone's composer asked for two background shells, `python3 -u -m http.server 8768` and `sleep 90; exit 3`. The turn ended ("started"), and the glass capsule beside ⋯ read `2`. | pass |
| 2 | The Background page | The capsule pushed the page: "Background" and the thread's title, Stop all, two running tiles with ticking clocks, the server's tile with `localhost:8768` and a copy glyph, and under Ended the earlier rows ("Lost" 8766 with `localhost:8766` whole, "Failed" `sleep 20; exit 3`, "Stopped" 8765). | pass |
| 3 | Stop from the phone | The tile's Stop, with no confirmation (only Stop all asks): within a few seconds the tile moved to the top of Ended as "Stopped", keeping its link, and nothing listened on port 8768 on the Mac. | pass |
| 4 | A failure notifies | When `sleep 90; exit 3` exited, the Mac's row read "▸ failed" and the phone received notifications. | pass |
| 5 | The notification opens the page | The owner tapped the failure's notification on the phone: the beta, in the background since the phone went to its Home Screen, opened the thread with its Background page on top. | pass |
| 6 | Seen on the phone clears it everywhere | After the page opened on the phone, the Mac's row lost its "failed" marker and went back to a quiet row, and the toolbar button lost its red dot: `tasksSeenAt`, written by the phone, reached the Mac through the hub. | pass |

### Findings

None. The owner received more than one notification; their texts were not recorded, so whether they were exactly the reply ("started") and the one `task:` failure is not established.

### Not checked

The Mac marking a failure seen by itself (frontmost window, panel open), Collapsed and Hidden keeping the thread, Stop all from the phone, a Codex task on the phone, a cold notification open (the app not running), the foreground banner's suppression under the page, VoiceOver, and Reduce Motion.
