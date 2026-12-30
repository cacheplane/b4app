## 2026-12-29: The projects' capsules on the new-thread page

- **Seen running** in the Mac test app, on made-up threads with the fake Codex: eight agents in seven projects, dark and light, at 1180 and 760 pt wide. One opened, "+4" opened with its projects' names and scrolled, a press outside closed it, and typing sent them away.
- **Processor time** of a debug build, window in front, over 12 s: 0.1% of a core with no agents at work, and 0.0% with seven capsules, six of them turning, while the thread list's own marks were held still in a throwaway build. With those marks moving as they do the window takes 37% to 43%, with or without capsules and with the list hidden: that was there before, and is not mended here.
- **Tests:** `ProjectCapsulesTests`, `CapsuleShelfTests`, `ProjectCapsulesViewTests` and `NewThreadHorizonTests`.
- **Full run** before the review's fixes, on a machine under heavy load: 4,857 Mac tests, all passing but three (`recentsAndProjects`, `aVersionThatDoesNotAnswerIsNotIncompatible`, `aLateReceiptLosesNeitherTheAcknowledgementNorTheRequest`), each of which passes on its own.
- **A fresh review** found nothing critical and four important things, each fixed with a test seen to fail first: a note taken back as the pointer came moved the row; an open capsule's rows changed place; "+3" could stay open over nothing when the window widened; and capsules slid under Reduce Motion.
- **On the iPad Simulator,** upright, dark and light, on made-up threads in four projects: at rest over the keyboard, one opened, and closed by a press outside.
- **The way back to rest,** from recordings of the iPad Simulator read frame by frame: before, the capsules were there half a second before the curve; now the first comes as it lands and all four are on it about 0.2 s after it stops.
- **Not checked:** VoiceOver by hand, and a real agent's work.
