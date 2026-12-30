## 2026-12-29: The projects' capsules on the new-thread page

- **Seen running** in the Mac test app, on made-up threads with the fake Codex: eight agents in seven projects, dark and light, at 1180 and 760 pt wide. One opened, "+4" opened with its projects' names and scrolled, a press outside closed it, and typing sent them away.
- **Processor time** of a debug build, window in front, over 12 s: 0.1% of a core with no agents at work, and 0.0% with seven capsules, six of them turning, while the thread list's own marks were held still in a throwaway build. With those marks moving as they do the window takes 37% to 43%, with or without capsules and with the list hidden: that was there before, and is not mended here.
- **Tests:** `ProjectCapsulesTests`, `CapsuleShelfTests`, `ProjectCapsulesViewTests` and `NewThreadHorizonTests`.
- **Not checked:** an iPad on screen, VoiceOver by hand, and a real agent's work.
