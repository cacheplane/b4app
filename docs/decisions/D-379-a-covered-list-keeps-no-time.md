## 2026-12-26 (the iPhone's covered list and its times)

- **D-379 Under a thread the iPhone's list does not read its times again (completes D-347's rule that a covered list redraws nothing).** A row's line, a card and a collapsed project's time sat in a timeline that ticked every minute, whether a thread covered the list or not, so each was drawn again once a minute under the thread. CI found it: on a slow runner a minute passed inside the test that counts a covered row's redraws.
  - **The rule.** While the list is covered its minutes stop. When it comes back the times are read at once, and each minute after that. A list that is only not in front, with the app away, ticks as before.
  - **Where.** `DrawsTime` (`Sources/WorkspaceUI/Sidebar/SidebarRow.swift`), which the row and the card used already and the heading now does too. Its schedule, `ListMinutes`, is one type that gives every minute or only the first, so covering the list and coming back never makes a new view: what the row, the card and the heading hold stays. The Mac's list draws no time and is never covered, so nothing changes there.
  - See `docs/verification/2026-12-26-refused-answers-and-sign-out.md`.
