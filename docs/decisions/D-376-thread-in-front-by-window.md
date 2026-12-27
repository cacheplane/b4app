## 2026-12-26 (the iPhone's thread in front after a launch into it)

- **D-376 Whether the iPhone's thread is in front goes by the list's window too (amends D-353).** A failed task's notification that launched the app opened the thread with its Background page on top, and once the owner went Back to the thread it counted as off screen (`isDetailOnScreen` stayed false) until a thread was opened again. While it is false a reply in that thread is not marked read and a banner is not held back for it.
  - **The cause.** Back from the page sets the split view's preferred column to the list while the thread stays on screen. `WorkspaceShell` allowed for that by asking whether the list was visible, and took that from the list's `onAppear` and `onDisappear`: D-353 found that a list made under a thread fires the first at once and never the second. Traced on the layout harness (iOS 26.5), by the button and by a swipe.
  - **The fix.** `sidebarVisible` in `WorkspaceShell` is told by `WindowWatch`, the signal D-353 gave `SidebarView`. Nothing else in the rule changed.
  - **Not by `WorkspaceModel.listCovered`,** which is not observed, so the shell would not hear it change.
  - `BackgroundPageTests` launches into the page and checks `isDetailOnScreen` after Back and a swipe back, at the list, and as the window widens and narrows.
