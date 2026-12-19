## 2026-12-19: Background tasks on the Mac, window checks

Follows `docs/verification/2026-12-18-background-tasks-mac-seen-and-hidden.md`. It covers the D-307 checks that record left: an unseen failure under Hidden, the window-inactive guard on marking seen, the panel's width stops, the window widening, relaunch restore, the palette opening the panel, and a second window.

### Builds

- Mac: the beta flavour from main `9dc8cea8` (build 1), against `hub.test.b4.run`.
- Claude Code 2.1.282.

### Method

Claude drove the beta in the background through the accessibility interface, the same way as the earlier record. The palette check needed the window frontmost, so for that step only it took full-screen control, which the owner approved.

The sidebar setting was changed with `viewSettings.set` on the beta coordinator's socket. One stamp and one read were written with the requests the app itself sends:
- `thread.update` with `tasksSeenAt`;
- `thread.markRead` for the turn's reply.

Failures came from background shells in the Claude Code thread (`sleep 20; exit 6`). Widths were read from the window's bounds in points, and the panel's stored state with `defaults export com.cacheplane.b4app.beta`.

### Checks

| # | Check | Observation | Result |
|---|---|---|---|
| 1 | No seen stamp while the window is inactive | The thread was selected, the panel open, the window drawn inactive (grey buttons) and ChatGPT frontmost. `sleep 20; exit 6` failed at 21:04:22Z and `tasksSeenAt` stayed at 05:37:31Z. The row read "failed" and the toolbar button had its red dot. Taking a screenshot did not change that; in the earlier record, clicking with the accessibility press made the window active. | pass |
| 2 | Hidden keeps an unseen failure | With the new-thread screen open and Hidden set, the list held one row: that thread, full-size with "failed". | pass |
| 3 | Hidden drops it once seen and read | Once its failure was stamped seen, the marker and red dot went. The row stayed while its reply was unread ("•"), then left the list once `thread.markRead` read the reply. | pass |
| 4 | The drag stops at 260 and 420 | Dragging the panel's edge 250 points left stopped it at 420 points plus its 1-point rule. Dragging it 320 points right stopped it at 260. The composer's width changed by 160 points, exactly 420 − 260. | pass |
| 5 | The window widens for the panel | With the panel closed, the window was dragged down to 900 points, the closed minimum. Opening the panel (260 wide) widened it to exactly 981, which is 240 + 480 + 260 + 1. Dragging the window's corner in then left it at 981. Dragging the panel out to 360 pushed the window to 1081, and the detail column kept its 480 points. | pass |
| 6 | Relaunch restores the panel | The stored state was `{"width":360,"paneId":"tasks","isOpen":true}`. After Quit and a relaunch, the window came back at 1081 points with the panel open at 360. | pass |
| 7 | The palette opens the panel | Window frontmost and drawn active, the thread selected, the panel closed: ⌘K, "show background", then Return on "Show Background Tasks". The palette closed, but the panel stayed closed. | **fail** |
| 8 | A second window | The beta has no New Window item (File: New Thread, Import Session, Find, Commands, Close, Close All; Window: only tab items), so no second window was opened. | not checked |
| 9 | Cleanup | The sidebar setting went back to Shown, and the panel to open at 300 points. The window stays 1081 points wide, where it was 1200: a background drag cannot widen it. | done |

### Findings

1. **"Show Background Tasks" from the palette does not open the panel** (check 7). `WorkspaceRootView` opens the panel when `model.backgroundRequest` changes, but only if `appearsActive` is true. The palette is a separate panel window that holds the keyboard when the command runs. The likely cause is that the main window does not count as active at that moment, so the request is dropped. Not yet confirmed in code or a test.
2. **The command field covers the Background tasks button at narrow widths.** The title bar's command field is `min(600, max(window − 540, 280))` wide and centred on the window, so its left edge sits at x 270. The panel button takes x 252 to 296 at every width the field doesn't reach the full 600 (under 1140 points). Seen at 900 (closed), 981 and 1081 (open): only a sliver of the button shows, and a click at its centre opens the palette. `CommandCenterButton.reserved` (540, 270 a side) predates the button, and the left side now runs to 296.
3. **The sidebar's title-bar buttons drop out at the open minimum.** At 981 and 1081 points with the panel open, View options, Search and New thread were gone from the sidebar's title bar, and the toolbar showed its overflow chevron at 1081. They come back when the panel closes. In the 2026-12-18 record they were there at 1200 points with the panel open.

### Not checked

- A second window, since the app offers none.
- The panel's resize cursor held through a drag; the background drags were raw input and their cursor was not observed.
- The tile clock stopping when the panel closes.
- VoiceOver and Reduce Motion.
