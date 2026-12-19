## 2026-12-18: Background tasks on the Mac, seen and kept

The two D-307 checks that `docs/verification/2026-12-18-background-tasks-on-the-iphone.md` left: the Mac marking a failure seen by itself, and Collapsed and Hidden keeping a thread that has a task. Same builds and thread as that record.

### Builds

- Mac: the beta flavour from main `9dc8cea8`, against `hub.test.b4.run`.
- Claude Code 2.1.282.

### Method

Claude drove the Mac beta in the background through the accessibility interface. It set the sidebar setting three ways:
- Collapsed: from the phone's view options through iPhone Mirroring. The setting is one synced row, and the Mac's View options menu cannot be opened in the background.
- Hidden, then back to Shown: with `viewSettings.set` on the beta coordinator's socket, the request the Mac's own menu sends. By then Mirroring was locked.

The tasks were background shells in the Claude Code thread, sent with `agent-workspace turn send`:
- `python3 -u -m http.server 8769`
- `sleep 300; exit 3`
- later `sleep 30; exit 4` and `sleep 30; exit 5`

The seen stamp was read with `thread show --json`. Throughout, System Events reported the Claude desktop app as the frontmost app.

### Checks

| # | Check | Observation | Result |
|---|---|---|---|
| 1 | Collapsed keeps a running thread | With two tasks running, the thread stayed full-size with "▸ 2". The three quiet threads folded into "3 more". | pass |
| 2 | Collapsed keeps an unseen failure | After `sleep 300; exit 3` failed (04:24:01Z; `tasksSeenAt` still 03:47:57Z) and no thread was selected, the thread stayed full-size with "▸ failed" above "3 more". | pass |
| 3 | The Mac marks a failure seen | With the panel open, selecting the thread at 05:35:15Z did three things: `tasksSeenAt` became `05:35:15.529Z`, the row's marker went from "failed" to "▸ 1", and the toolbar button showed its count with no red dot. Mirroring was locked, so the phone could not have written it. | pass |
| 4 | A failure while the thread is shown | With the thread still selected and the panel open, `sleep 30; exit 4` failed at 05:36:09.361Z and was stamped seen at 05:36:09.673Z. `sleep 30; exit 5` was stamped at 05:37:31.296Z, 0.3 s after it failed at 05:37:30.999Z, after the driver had released its hold on the window. | pass |
| 5 | Hidden keeps a running thread | With 8769 running and its failures seen, "3 more" disappeared and the thread stayed full-size with "▸ 1". | pass |
| 6 | Cleanup | 8769 was stopped with `agent-workspace task stop`: its tile moved to Ended as "Stopped", and nothing listened on the port. The setting was put back to Shown; arrangement and Show archived were not changed. | done |

### Findings

None in the app. One limit of the method: while Claude drove it in the background, macOS drew the beta's window as active (coloured window buttons), even though System Events named Claude as the frontmost app. So `appearsActive` was true, and marking seen in checks 3 and 4 is what the code asks for. Because of this, the opposite case was not observed: a failure staying unseen while the window is not frontmost.

### Not checked

- An unseen failure under Hidden (only a running task was tried).
- A thread disappearing under Hidden once its last task ended: the thread was selected, so it stayed.
- The window-inactive guard (see Findings).
- Window widening, the drag stops, relaunch restore, a second window, the palette opening the panel, VoiceOver and Reduce Motion.
